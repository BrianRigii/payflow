# A merchant's credential for the API (ADR 0001).
#
# The raw key is generated on create and exposed once, through #token, on
# that in-memory instance. Only its SHA-256 digest is stored, so a database
# leak reveals no usable keys.
class ApiKey < ApplicationRecord
  PREFIX = "pf_test_".freeze
  RANDOM_LENGTH = 32 # base58 characters, about 187 bits of entropy
  USAGE_WRITE_INTERVAL = 1.minute

  belongs_to :merchant

  # Changing these would silently swap or invalidate a merchant's key.
  attr_readonly :token_digest, :token_hint

  attr_reader :token

  before_validation :generate_token, on: :create

  validates :name, presence: true, length: { maximum: 100 }
  validates :token_digest, :token_hint, presence: true

  scope :active, -> { where(revoked_at: nil) }

  def self.digest(token)
    Digest::SHA256.hexdigest(token)
  end

  # Returns the active key for a raw token, or nil. One indexed query,
  # with the merchant loaded alongside.
  def self.authenticate(token)
    return if token.blank?

    active.eager_load(:merchant).merge(Merchant.active).find_by(token_digest: digest(token))
  end

  def revoked?
    revoked_at.present?
  end

  def revoke!
    update!(revoked_at: Time.current) unless revoked?
  end

  # Called on every authenticated request. Writes at most once per minute
  # so busy merchants don't cause a database write per request.
  # update_column skips validations, callbacks and updated_at on purpose:
  # this is usage tracking, not a change to the key.
  def record_usage!
    return if last_used_at && last_used_at > USAGE_WRITE_INTERVAL.ago

    update_column(:last_used_at, Time.current)
  end

  private

  def generate_token
    @token = PREFIX + SecureRandom.base58(RANDOM_LENGTH)
    self.token_digest = self.class.digest(@token)
    self.token_hint = @token.last(4)
  end
end
