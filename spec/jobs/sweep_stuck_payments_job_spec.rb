require "rails_helper"

RSpec.describe SweepStuckPaymentsJob do
  include ActiveJob::TestHelper

  let(:now) { Time.zone.parse("2026-12-15 12:00:00") }

  def pending_since(age)
    travel_to(now - age) { create(:payment) }
  end

  def processing_since(age)
    travel_to(now - age) { create(:payment, :processing) }
  end

  def sweep(at: now)
    travel_to(at) { described_class.perform_now }
  end

  describe "choosing payments" do
    it "re-enqueues payments pending longer than #{described_class::PENDING_AFTER.inspect}" do
      stale = pending_since(6.minutes)
      pending_since(2.minutes)

      expect { sweep }.to have_enqueued_job(ProcessPaymentJob).with(stale).exactly(:once)
    end

    it "re-enqueues payments processing longer than #{described_class::PROCESSING_AFTER.inspect}" do
      stale = processing_since(16.minutes)
      processing_since(10.minutes) # May still be inside its retry chain.

      expect { sweep }.to have_enqueued_job(ProcessPaymentJob).with(stale).exactly(:once)
    end

    it "ignores succeeded and failed payments" do
      travel_to(now - 1.hour) { create(:payment, :succeeded) && create(:payment, :failed) }

      expect { sweep }.not_to have_enqueued_job(ProcessPaymentJob)
    end
  end

  describe "sweeping each payment at most once per #{described_class::RESWEEP_AFTER.inspect}" do
    it "records when a payment was swept" do
      stale = pending_since(6.minutes)

      sweep

      expect(stale.reload.last_swept_at).to eq(now)
    end

    it "skips a payment swept recently, and sweeps it again later" do
      stale = processing_since(1.hour)
      sweep

      expect { sweep(at: now + 10.minutes) }.not_to have_enqueued_job(ProcessPaymentJob)
      expect { sweep(at: now + 16.minutes) }.to have_enqueued_job(ProcessPaymentJob).with(stale)
    end

    it "sweeps at most #{described_class::BATCH_SIZE} payments per run, oldest first" do
      stub_const("#{described_class}::BATCH_SIZE", 2)
      oldest = pending_since(30.minutes)
      older = pending_since(20.minutes)
      pending_since(10.minutes)

      expect { sweep }.to have_enqueued_job(ProcessPaymentJob).exactly(2).times
      expect(ProcessPaymentJob).to have_been_enqueued.with(oldest)
      expect(ProcessPaymentJob).to have_been_enqueued.with(older)
    end
  end

  describe "reporting" do
    before { allow(Rails.error).to receive(:report) }

    it "reports payments stuck longer than #{described_class::REPORT_AFTER.inspect}, with what to look up" do
      stuck = processing_since(45.minutes)

      sweep

      expect(Rails.error).to have_received(:report).with(
        an_instance_of(described_class::StuckPayment),
        handled: true, severity: :warning,
        context: { payment_id: stuck.id, reference: stuck.reference, status: "processing", stuck_minutes: 45 }
      )
    end

    it "re-enqueues without reporting payments stuck for a shorter time" do
      processing_since(20.minutes)

      sweep

      expect(Rails.error).not_to have_received(:report)
    end
  end

  describe "scheduling" do
    it "runs one sweep at a time" do
      expect(described_class.concurrency_limit).to eq(1)
    end

    it "is a recurring task every 5 minutes in development and production" do
      # Parsed the way Solid Queue parses it (ERB, then YAML with aliases).
      schedule = ActiveSupport::ConfigurationFile.parse(Rails.root.join("config/recurring.yml"))

      %w[development production].each do |env|
        expect(schedule.dig(env, "sweep_stuck_payments")).to include(
          "class" => "SweepStuckPaymentsJob", "schedule" => "every 5 minutes"
        )
      end
    end
  end
end
