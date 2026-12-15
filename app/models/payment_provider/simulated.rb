module PaymentProvider
  # A stand-in payment provider with predictable outcomes, chosen by the
  # amount's last two minor-unit digits (ADR 0007):
  #
  #   51  declined, insufficient_funds
  #   52  declined, do_not_honor
  #   53  charged, then the first response is lost (Timeout)
  #   54  Unavailable for the first two requests, then approved
  #   55  always Unavailable
  #   any other ending: approved
  #
  # Each reference is charged at most once: a retry returns the recorded
  # outcome. Never call this inside a database transaction of your own; a
  # real provider can't be rolled back, and the simulator shouldn't be either.
  class Simulated
    DECLINES = {
      51 => [ "insufficient_funds", "The customer's account has insufficient funds." ],
      52 => [ "do_not_honor", "The customer's bank declined the payment." ]
    }.freeze
    LOST_RESPONSE = 53
    UNAVAILABLE_TWICE = 54
    ALWAYS_UNAVAILABLE = 55

    attr_reader :latency

    def initialize(latency:)
      @latency = latency
    end

    def charge(reference:, amount_minor:, currency:)
      sleep(latency) if latency.positive?

      charge = record_request(reference, amount_minor, currency)
      raise Timeout, "No response for #{reference}" if lost_response?(charge)
      raise Unavailable, "Provider unavailable" unless charge.decided?

      result_for(charge)
    end

    private

    # Finds or creates the row for this reference, counts the request, and
    # decides the outcome once. The row lock serialises concurrent retries,
    # so two requests can't both decide.
    def record_request(reference, amount_minor, currency)
      charge = SimulatedProviderCharge.create_or_find_by!(reference: reference) do |new_charge|
        new_charge.amount_minor = amount_minor
        new_charge.currency = currency
      end

      charge.with_lock do
        if charge.amount_minor != amount_minor || charge.currency != currency
          raise RequestMismatch, "#{reference} was first sent with a different amount or currency"
        end

        charge.request_count += 1
        decide(charge) if !charge.decided? && available?(charge)
        charge.save!
      end
      charge
    end

    def available?(charge)
      case ending(charge)
      when ALWAYS_UNAVAILABLE then false
      when UNAVAILABLE_TWICE then charge.request_count > 2
      else true
      end
    end

    def decide(charge)
      code, _message = DECLINES[ending(charge)]
      charge.outcome = code ? "declined" : "approved"
      charge.decline_code = code
      charge.provider_reference = "SIM#{SecureRandom.alphanumeric(12).upcase}"
      charge.decided_at = Time.current
    end

    # The charge was made, but the first response never reached the caller.
    def lost_response?(charge)
      ending(charge) == LOST_RESPONSE && charge.request_count == 1
    end

    def result_for(charge)
      Result.new(
        status: charge.outcome.to_sym,
        provider_reference: charge.provider_reference,
        decline_code: charge.decline_code,
        decline_message: DECLINES.dig(ending(charge), 1)
      )
    end

    def ending(charge)
      charge.amount_minor % 100
    end
  end
end
