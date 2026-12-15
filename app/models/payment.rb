# A merchant's request to collect money. Money rules: ADR 0004.
# Idempotency and references: ADR 0003.
class Payment < ApplicationRecord
  # ISO 4217 code => number of minor-unit digits. Adding a currency means
  # adding it here with its exponent.
  CURRENCIES = { "KES" => 2, "USD" => 2 }.freeze
  # Safety cap: 1,000,000.00 in a 2-digit currency.
  MAX_AMOUNT_MINOR = 100_000_000

  REFERENCE_PREFIX = "PF".freeze
  # Crockford base32: digits and letters without I, L, O and U.
  REFERENCE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ".chars.freeze
  REFERENCE_LENGTH = 10
  REFERENCE_ATTEMPTS = 3

  # The fields that define "the same request" for idempotency.
  FINGERPRINT_FIELDS = %w[amount_minor currency merchant_reference description].freeze

  # Allowed moves. Anything else, including leaving a final state, is refused.
  TRANSITIONS = {
    "pending" => %w[processing],
    "processing" => %w[succeeded failed]
  }.freeze

  class InvalidTransition < StandardError; end
  class IdempotencyKeyReused < StandardError; end

  belongs_to :merchant

  # instance_methods: false removes the generated bang methods
  # (succeeded!, failed!...), which would change status without the
  # timestamps and checks below. Predicates are defined by hand.
  enum :status, { pending: "pending", processing: "processing",
                  succeeded: "succeeded", failed: "failed" },
       validate: true, instance_methods: false
  statuses.each_key { |name| define_method("#{name}?") { status == name } }

  # Nothing about the request can change once the payment exists.
  attr_readonly :merchant_id, :reference, :amount_minor, :currency, :merchant_reference,
                :description, :idempotency_key, :request_fingerprint

  normalizes :currency, with: ->(currency) { currency.strip.upcase }

  before_validation :assign_reference, :assign_request_fingerprint, on: :create

  validates :amount_minor, presence: true,
                           numericality: { only_integer: true, greater_than: 0,
                                           less_than_or_equal_to: MAX_AMOUNT_MINOR }
  validates :currency, inclusion: { in: CURRENCIES.keys, message: "is not supported" }
  validates :merchant_reference, length: { maximum: 100 }
  validates :description, length: { maximum: 255 }
  validates :idempotency_key, presence: true, length: { maximum: 255 }
  validates :reference, :request_fingerprint, presence: true
  validates :status, inclusion: { in: %w[pending], message: "must be pending when created" }, on: :create
  validate :status_change_is_allowed, on: :update, if: :will_save_change_to_status?

  # Creates a payment, or returns the existing one for a retried request.
  # Returns [payment, replayed]. Raises IdempotencyKeyReused when the key
  # was already used for a different request, RecordInvalid when invalid.
  def self.create_idempotently!(merchant:, idempotency_key:, params:)
    payment = merchant.payments.new(params)
    payment.idempotency_key = idempotency_key

    existing = find_by(merchant: merchant, idempotency_key: idempotency_key)
    return [ replay!(existing, payment), true ] if existing

    insert_with_unique_reference!(payment)
    [ payment, false ]
  rescue ActiveRecord::RecordNotUnique
    # Lost a race: another request with this key inserted between our
    # check and our INSERT, and the unique index stopped us.
    [ replay!(find_by!(merchant: merchant, idempotency_key: idempotency_key), payment), true ]
  end

  def self.generate_reference
    REFERENCE_PREFIX + Array.new(REFERENCE_LENGTH) { REFERENCE_ALPHABET.sample(random: SecureRandom) }.join
  end

  def self.replay!(existing, attempted)
    raise IdempotencyKeyReused unless existing.request_fingerprint == attempted.fingerprint
    existing
  end
  private_class_method :replay!

  # requires_new: a failed INSERT rolls back only its own savepoint, so
  # the caller's transaction (if any) stays usable for the retry/lookup.
  #
  # The processing job is enqueued in the same transaction as the INSERT:
  # with Solid Queue in the main database (ADR 0005), the payment and its
  # job commit together or not at all. Replays never reach this method, so
  # they never enqueue a second job (ADR 0007).
  def self.insert_with_unique_reference!(payment)
    attempts = 0
    begin
      attempts += 1
      transaction(requires_new: true) do
        payment.save!
        ProcessPaymentJob.perform_later(payment)
      end
    rescue ActiveRecord::RecordNotUnique => e
      raise unless e.message.include?("index_payments_on_reference") && attempts < REFERENCE_ATTEMPTS
      payment.reference = generate_reference
      retry
    end
  end
  private_class_method :insert_with_unique_reference!

  # SHA-256 of the defining fields, after type casting and normalisation,
  # so 150000 and "150000", or "kes" and "KES", fingerprint identically.
  def fingerprint
    Digest::SHA256.hexdigest(FINGERPRINT_FIELDS.index_with { |field| self[field] }.to_json)
  end

  def start_processing!
    transition_to!("processing", processing_at: Time.current)
  end

  def succeed!(provider_reference: nil)
    transition_to!("succeeded", succeeded_at: Time.current, provider_reference: provider_reference)
  end

  def fail!(code:, message:, provider_reference: nil)
    transition_to!("failed", failed_at: Time.current, failure_code: code, failure_message: message,
                             provider_reference: provider_reference)
  end

  # succeeded and failed are final: no transition leaves them.
  def final?
    succeeded? || failed?
  end

  private

  # with_lock runs SELECT ... FOR UPDATE and reloads the row, so the check
  # sees the latest committed state, and no other transition can run on
  # this payment until ours commits.
  def transition_to!(new_status, **attributes)
    with_lock do
      raise InvalidTransition, "#{status} -> #{new_status}" unless allowed_transition?(status, new_status)

      update!(status: new_status, **attributes)
    end
  end

  def allowed_transition?(from, to)
    TRANSITIONS.fetch(from, []).include?(to)
  end

  def status_change_is_allowed
    from, to = status_change_to_be_saved
    errors.add(:status, "cannot change from #{from} to #{to}") unless allowed_transition?(from, to)
  end

  def assign_reference
    self.reference ||= self.class.generate_reference
  end

  def assign_request_fingerprint
    self.request_fingerprint = fingerprint
  end
end
