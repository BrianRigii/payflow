# Charges a payment through the provider and records the outcome (ADR 0007).
#
# Enqueued in the same transaction that inserts the payment. Solid Queue may
# deliver it more than once, so every step is safe to repeat:
#
#   1. Lock the payment briefly: stop if it is final, otherwise make sure it
#      is processing. A run interrupted after this step resumes here.
#   2. Call the provider with no lock or transaction held. The payment
#      reference is the provider's idempotency key, so a repeated call
#      returns the original charge instead of charging again.
#   3. Lock the payment briefly and record the result, unless another run
#      already recorded one.
class ProcessPaymentJob < ApplicationJob
  ATTEMPTS = 5

  queue_as :payments

  # Reduces duplicate runs: a second job for the same payment waits until the
  # first finishes. If a worker dies mid-run, the slot frees itself after
  # `duration`. The steps above keep any duplicate that still runs harmless.
  limits_concurrency to: 1, key: ->(payment) { payment.id }, duration: 5.minutes

  # Timeouts and outages: the outcome is unknown or not decided yet, so try
  # again with the same reference. Waits grow polynomially (about 3 s, 18 s,
  # 83 s, 258 s). Declines are results, not errors, so they never retry.
  #
  # When the attempts run out, the payment stays processing: failing it
  # could be wrong if the money moved. The sweeper re-enqueues it later.
  retry_on PaymentProvider::TransientError, wait: :polynomially_longer, attempts: ATTEMPTS do |job, error|
    payment = job.arguments.first
    Rails.error.report(error, handled: true, severity: :warning,
                              context: { payment_id: payment.id, reference: payment.reference })
  end

  def perform(payment)
    return unless prepare(payment)

    result = PaymentProvider.current.charge(
      reference: payment.reference, amount_minor: payment.amount_minor, currency: payment.currency
    )
    record(payment, result)
  end

  private

  # Returns false when there is nothing left to do.
  def prepare(payment)
    payment.with_lock do
      payment.start_processing! if payment.pending?
      payment.processing?
    end
  end

  def record(payment, result)
    payment.with_lock do
      next if payment.final? # Another run got here first.

      if result.approved?
        payment.succeed!(provider_reference: result.provider_reference)
      else
        payment.fail!(code: result.decline_code, message: result.decline_message,
                      provider_reference: result.provider_reference)
      end
    end
  end
end
