# The public shape of a payment. Amounts stay in integer minor units
# (ADR 0004). idempotency_key and request_fingerprint are internal and
# deliberately absent.
class PaymentSerializer
  FIELDS = %i[
    id reference merchant_reference amount_minor currency description status
    failure_code failure_message created_at processing_at succeeded_at failed_at
  ].freeze

  def self.render(payment)
    payment.slice(*FIELDS)
  end
end
