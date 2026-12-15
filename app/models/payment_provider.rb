# The boundary between payment processing and whoever moves the money
# (ADR 0007). The job calls PaymentProvider.current.charge and handles:
#
# - a Result, approved or declined (final either way), or
# - a TransientError (Timeout, Unavailable): the outcome is unknown or not
#   yet decided, so retry later with the same reference, or
# - another Error: a bug or a misuse, not worth retrying.
#
# A real provider would be another class with the same #charge.
module PaymentProvider
  Result = Data.define(:status, :provider_reference, :decline_code, :decline_message) do
    def approved? = status == :approved
    def declined? = status == :declined
  end

  class Error < StandardError; end
  class TransientError < Error; end
  # No response arrived in time: the charge may or may not have happened.
  class Timeout < TransientError; end
  # The provider refused to take the request: nothing happened.
  class Unavailable < TransientError; end
  # The same reference arrived with a different amount or currency.
  class RequestMismatch < Error; end

  def self.current
    Simulated.new(latency: Rails.configuration.x.simulated_provider_latency)
  end
end
