require "rails_helper"

# Uses the real simulated provider (no delay in tests): its outcomes are
# chosen by the amount's last two digits, so every case is predictable.
RSpec.describe ProcessPaymentJob do
  include ActiveJob::TestHelper

  let(:provider) { PaymentProvider::Simulated.new(latency: 0) }

  before { allow(PaymentProvider).to receive(:current).and_return(provider) }

  def provider_record(payment)
    SimulatedProviderCharge.find_by(reference: payment.reference)
  end

  describe "outcomes" do
    it "marks an approved payment succeeded and keeps the provider's reference" do
      payment = create(:payment, amount_minor: 150_000)

      described_class.perform_now(payment)

      expect(payment.reload).to be_succeeded
      expect(payment.succeeded_at).to be_present
      expect(payment.processing_at).to be_present
      expect(payment.provider_reference).to eq(provider_record(payment).provider_reference)
    end

    it "marks a declined payment failed with the provider's code and message" do
      payment = create(:payment, amount_minor: 150_051)

      described_class.perform_now(payment)

      expect(payment.reload).to be_failed
      expect(payment).to have_attributes(
        failure_code: "insufficient_funds",
        failure_message: "The customer's account has insufficient funds.",
        provider_reference: provider_record(payment).provider_reference
      )
    end
  end

  describe "running more than once (at-least-once delivery)" do
    it "does nothing for a payment that is already final" do
      payment = create(:payment, :succeeded)
      expect(provider).not_to receive(:charge)

      described_class.perform_now(payment)

      expect(payment.reload).to be_succeeded
    end

    it "finishes a payment left in processing by an interrupted run" do
      payment = create(:payment, :processing)

      described_class.perform_now(payment)

      expect(payment.reload).to be_succeeded
    end

    it "charges once when run twice in a row" do
      payment = create(:payment)

      2.times { described_class.perform_now(payment) }

      expect(payment.reload).to be_succeeded
      expect(SimulatedProviderCharge.where(reference: payment.reference).count).to eq(1)
    end

    it "accepts a result another run recorded while this one waited on the provider" do
      payment = create(:payment)
      allow(provider).to receive(:charge).and_wrap_original do |original, **args|
        result = original.call(**args)
        Payment.find(payment.id).succeed!(provider_reference: result.provider_reference)
        result
      end

      expect { described_class.perform_now(payment) }.not_to raise_error
      expect(payment.reload).to be_succeeded
    end

    it "allows only one run per payment at a time" do
      expect(described_class.concurrency_limit).to eq(1)
      payment = build_stubbed(:payment)

      expect(described_class.concurrency_key.call(payment)).to eq(payment.id)
    end
  end

  describe "transient provider failures" do
    it "retries a lost response and finds the original charge, without charging twice" do
      payment = create(:payment, amount_minor: 150_053)

      perform_enqueued_jobs { described_class.perform_later(payment) }

      expect(payment.reload).to be_succeeded
      expect(provider_record(payment)).to have_attributes(request_count: 2, outcome: "approved")
      expect(payment.provider_reference).to eq(provider_record(payment).provider_reference)
    end

    it "retries while the provider is unavailable, then succeeds" do
      payment = create(:payment, amount_minor: 150_054)

      perform_enqueued_jobs { described_class.perform_later(payment) }

      expect(payment.reload).to be_succeeded
      expect(provider_record(payment).request_count).to eq(3)
    end

    it "leaves the payment processing and reports it when retries run out" do
      payment = create(:payment, amount_minor: 150_055)
      allow(Rails.error).to receive(:report).and_call_original

      perform_enqueued_jobs { described_class.perform_later(payment) }

      expect(payment.reload).to be_processing # Never failed automatically (ADR 0007).
      expect(provider_record(payment).request_count).to eq(described_class::ATTEMPTS)
      expect(Rails.error).to have_received(:report).with(
        an_instance_of(PaymentProvider::Unavailable),
        handled: true, severity: :warning,
        context: { payment_id: payment.id, reference: payment.reference }
      )
    end
  end
end
