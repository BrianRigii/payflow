require "rails_helper"

RSpec.describe PaymentProvider::Simulated do
  subject(:provider) { described_class.new(latency: 0) }

  def charge(amount_minor, reference: "PF0000000001", currency: "KES")
    provider.charge(reference: reference, amount_minor: amount_minor, currency: currency)
  end

  def record(reference = "PF0000000001")
    SimulatedProviderCharge.find_by!(reference: reference)
  end

  describe "approval" do
    it "approves ordinary amounts and records the charge" do
      result = charge(150_000)

      expect(result).to be_approved
      expect(result.provider_reference).to match(/\ASIM[0-9A-Z]{12}\z/)
      expect(record).to have_attributes(
        outcome: "approved", amount_minor: 150_000, currency: "KES",
        provider_reference: result.provider_reference, request_count: 1
      )
    end
  end

  describe "declines" do
    it "declines amounts ending in 51 with insufficient_funds" do
      result = charge(150_051)

      expect(result).to be_declined
      expect(result.decline_code).to eq("insufficient_funds")
      expect(result.decline_message).to be_present
      expect(record.outcome).to eq("declined")
    end

    it "declines amounts ending in 52 with do_not_honor" do
      expect(charge(150_052).decline_code).to eq("do_not_honor")
    end
  end

  describe "idempotency by reference" do
    it "returns the original charge when the same request is retried" do
      first = charge(150_000)
      second = charge(150_000)

      expect(second).to eq(first)
      expect(SimulatedProviderCharge.count).to eq(1)
      expect(record.request_count).to eq(2)
    end

    it "returns the original decline instead of re-deciding" do
      charge(150_051)

      expect(charge(150_051).decline_code).to eq("insufficient_funds")
    end

    it "refuses a retry whose amount or currency differs" do
      charge(150_000)

      expect { charge(999_900) }.to raise_error(PaymentProvider::RequestMismatch)
      expect { charge(150_000, currency: "USD") }.to raise_error(PaymentProvider::RequestMismatch)
    end
  end

  describe "transient failures" do
    it "charges amounts ending in 53, then loses the first response" do
      expect { charge(150_053) }.to raise_error(PaymentProvider::Timeout)
      expect(record.outcome).to eq("approved") # The money moved.

      retried = charge(150_053)

      expect(retried).to be_approved
      expect(retried.provider_reference).to eq(record.provider_reference)
      expect(SimulatedProviderCharge.count).to eq(1)
    end

    it "is unavailable for the first two requests of amounts ending in 54" do
      2.times { expect { charge(150_054) }.to raise_error(PaymentProvider::Unavailable) }
      expect(record.outcome).to be_nil

      expect(charge(150_054)).to be_approved
    end

    it "is always unavailable for amounts ending in 55" do
      3.times { expect { charge(150_055) }.to raise_error(PaymentProvider::Unavailable) }
      expect(record).to have_attributes(outcome: nil, request_count: 3)
    end

    it "classifies timeouts and outages as transient, and mismatches as permanent" do
      expect(PaymentProvider::Timeout).to be < PaymentProvider::TransientError
      expect(PaymentProvider::Unavailable).to be < PaymentProvider::TransientError
      expect(PaymentProvider::RequestMismatch).not_to be < PaymentProvider::TransientError
    end
  end

  describe "latency" do
    it "waits the configured delay before answering, like a network call" do
      slow = described_class.new(latency: 0.25)
      expect(slow).to receive(:sleep).with(0.25)

      slow.charge(reference: "PF0000000002", amount_minor: 1_000, currency: "KES")
    end
  end

  describe "PaymentProvider.current" do
    it "is the simulator, with the configured latency (none in tests)" do
      expect(PaymentProvider.current).to be_a(described_class)
      expect(PaymentProvider.current.latency).to eq(0)
    end
  end
end
