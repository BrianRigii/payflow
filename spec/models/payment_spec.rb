require "rails_helper"

RSpec.describe Payment, type: :model do
  describe "validations" do
    it "is valid with a merchant, amount, currency and idempotency key" do
      expect(build(:payment)).to be_valid
    end

    describe "amount_minor (ADR 0004)" do
      it "is required" do
        expect(build(:payment, amount_minor: nil)).not_to be_valid
      end

      it "must be a whole number of minor units" do
        # Without this check Rails would silently cast "15.5" to 15.
        payment = build(:payment, amount_minor: "15.5")

        expect(payment).not_to be_valid
        expect(payment.errors[:amount_minor]).to include("must be an integer")
      end

      it "must be positive" do
        expect(build(:payment, amount_minor: 0)).not_to be_valid
        expect(build(:payment, amount_minor: -100)).not_to be_valid
      end

      it "is capped at 1,000,000.00 per payment" do
        expect(build(:payment, amount_minor: 100_000_000)).to be_valid
        expect(build(:payment, amount_minor: 100_000_001)).not_to be_valid
      end

      it "is enforced as positive by the database too" do
        # save!(validate: false) also skips before_validation callbacks, so
        # set the fields they would assign: the amount must be the only fault.
        payment = build(:payment, amount_minor: -1, reference: "PF0000000000", request_fingerprint: "x")

        expect { payment.save!(validate: false) }.to raise_error(ActiveRecord::StatementInvalid, /payments_amount_positive/)
      end
    end

    describe "currency" do
      it "accepts KES and USD, normalised to upper case" do
        expect(build(:payment, currency: "usd").currency).to eq("USD")
        expect(build(:payment, currency: " kes ")).to be_valid
      end

      it "rejects currencies outside the allow-list" do
        payment = build(:payment, currency: "EUR")

        expect(payment).not_to be_valid
        expect(payment.errors[:currency]).to include("is not supported")
      end
    end

    it "requires an idempotency key" do
      expect(build(:payment, idempotency_key: "")).not_to be_valid
    end

    it "limits free-text lengths" do
      expect(build(:payment, merchant_reference: "x" * 101)).not_to be_valid
      expect(build(:payment, description: "x" * 256)).not_to be_valid
    end
  end

  describe "on create" do
    let(:payment) { create(:payment) }

    it "assigns a PF reference of 10 Crockford base32 characters" do
      # Crockford base32 has no I, L, O or U.
      expect(payment.reference).to match(/\APF[0-9A-HJKMNP-TV-Z]{10}\z/)
    end

    it "fingerprints the request fields" do
      expect(payment.request_fingerprint).to match(/\A\h{64}\z/)
    end

    it "starts pending" do
      expect(payment).to be_pending
    end

    it "cannot be created in any other state" do
      expect(build(:payment, status: "succeeded")).not_to be_valid
    end
  end

  describe "immutability" do
    it "does not allow the amount or currency to change after creation" do
      payment = create(:payment)

      expect { payment.amount_minor = 1 }.to raise_error(ActiveRecord::ReadonlyAttributeError)
      expect { payment.currency = "USD" }.to raise_error(ActiveRecord::ReadonlyAttributeError)
    end
  end

  describe "state transitions" do
    it "moves pending -> processing, recording the time" do
      payment = create(:payment)

      freeze_time do
        payment.start_processing!

        expect(payment.reload).to be_processing
        expect(payment.processing_at).to eq(Time.current)
      end
    end

    it "moves processing -> succeeded" do
      payment = create(:payment, :processing)

      payment.succeed!

      expect(payment.reload).to be_succeeded
      expect(payment.succeeded_at).to be_present
    end

    it "moves processing -> failed with a reason" do
      payment = create(:payment, :processing)

      payment.fail!(code: "declined", message: "The payer declined the request.")

      expect(payment.reload).to have_attributes(status: "failed", failure_code: "declined", failed_at: be_present)
    end

    it "refuses to skip states" do
      payment = create(:payment)

      expect { payment.succeed! }.to raise_error(Payment::InvalidTransition, "pending -> succeeded")
      expect(payment.reload).to be_pending
    end

    it "never leaves a final state" do
      payment = create(:payment, :succeeded)

      expect { payment.fail!(code: "x", message: "y") }.to raise_error(Payment::InvalidTransition)
    end

    it "enforces transitions even for direct updates" do
      payment = create(:payment)

      expect { payment.update!(status: "succeeded") }.to raise_error(ActiveRecord::RecordInvalid, /cannot change from pending to succeeded/)
    end

    it "re-reads the current state under a row lock before transitioning" do
      payment = create(:payment, :processing)
      stale_copy = Payment.find(payment.id) # loaded while still processing

      payment.succeed!

      # The stale copy still says "processing" in memory, but the locked
      # re-read sees "succeeded", so failing it is refused.
      expect { stale_copy.fail!(code: "x", message: "y") }.to raise_error(Payment::InvalidTransition, "succeeded -> failed")
    end
  end

  describe ".create_idempotently! (ADR 0003)" do
    let(:merchant) { create(:merchant) }
    let(:params) { { amount_minor: 150_000, currency: "KES", merchant_reference: "ORDER-1" } }

    def create_payment(key: "key-1", attributes: params, for_merchant: merchant)
      described_class.create_idempotently!(merchant: for_merchant, idempotency_key: key, params: attributes)
    end

    it "creates a payment for a new key" do
      payment, replayed = create_payment

      expect(payment).to be_persisted
      expect(replayed).to be(false)
    end

    it "returns the existing payment when the same request is retried" do
      original, = create_payment

      expect { @retry = create_payment }.not_to change(Payment, :count)
      expect(@retry).to eq([ original, true ])
    end

    it "treats equivalent values as the same request" do
      original, = create_payment

      retried, replayed = create_payment(attributes: params.merge(amount_minor: "150000", currency: "kes"))

      expect(retried).to eq(original)
      expect(replayed).to be(true)
    end

    it "rejects a reused key with a different request" do
      create_payment

      expect { create_payment(attributes: params.merge(amount_minor: 999)) }
        .to raise_error(Payment::IdempotencyKeyReused)
    end

    it "scopes keys per merchant" do
      create_payment

      payment, replayed = create_payment(for_merchant: create(:merchant))

      expect(payment).to be_persisted
      expect(replayed).to be(false)
      expect(Payment.count).to eq(2)
    end

    it "raises a validation error for invalid params and creates nothing" do
      expect { create_payment(attributes: params.merge(currency: "EUR")) }
        .to raise_error(ActiveRecord::RecordInvalid)
      expect(Payment.count).to eq(0)
    end

    it "resolves a race where another request inserted the same key first" do
      winner, = create_payment
      # Simulate the race: our existence check ran before the winner's
      # INSERT committed, so it found nothing. Our INSERT then hits the
      # unique index, and we must return the winner's payment.
      lookups = 0
      allow(described_class).to receive(:find_by).and_wrap_original do |original, *args, **kwargs|
        lookups += 1
        lookups == 1 ? nil : original.call(*args, **kwargs)
      end

      payment, replayed = create_payment

      expect(payment).to eq(winner)
      expect(replayed).to be(true)
      expect(Payment.count).to eq(1)
    end

    it "retries with a new reference if the generated one collides" do
      existing = create(:payment)
      allow(described_class).to receive(:generate_reference)
        .and_return(existing.reference, "PF0000000001")

      payment, = create_payment

      expect(payment.reference).to eq("PF0000000001")
    end

    describe "enqueueing ProcessPaymentJob (ADR 0007)" do
      it "enqueues processing for a new payment" do
        payment = nil

        expect { payment, = create_payment }.to have_enqueued_job(ProcessPaymentJob).exactly(:once)
        expect(ProcessPaymentJob).to have_been_enqueued.with(payment).on_queue("payments")
      end

      it "does not enqueue again for a replayed request" do
        create_payment

        expect { create_payment }.not_to have_enqueued_job(ProcessPaymentJob)
      end

      it "does not enqueue when the payment is invalid" do
        expect { create_payment(attributes: params.merge(currency: "EUR")) }
          .to raise_error(ActiveRecord::RecordInvalid)
        expect(ProcessPaymentJob).not_to have_been_enqueued
      end

      it "enqueues once when a reference collision forces a second insert" do
        existing = create(:payment)
        allow(described_class).to receive(:generate_reference).and_return(existing.reference, "PF0000000001")

        expect { create_payment }.to have_enqueued_job(ProcessPaymentJob).exactly(:once)
      end

      context "with the Solid Queue adapter" do
        around do |example|
          original = ActiveJob::Base.queue_adapter
          ActiveJob::Base.queue_adapter = :solid_queue
          example.run
        ensure
          ActiveJob::Base.queue_adapter = original
        end

        it "rolls back the job together with the payment" do
          ActiveRecord::Base.transaction(requires_new: true) do
            create_payment
            raise ActiveRecord::Rollback
          end

          expect(Payment.count).to eq(0)
          expect(SolidQueue::Job.where(class_name: "ProcessPaymentJob")).to be_empty
        end
      end
    end
  end
end
