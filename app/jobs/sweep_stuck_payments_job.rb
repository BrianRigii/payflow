# The safety net for payment processing (ADR 0007), run every 5 minutes by
# Solid Queue's scheduler (config/recurring.yml).
#
# Finds payments that should have settled by now and enqueues
# ProcessPaymentJob for them again. That is always safe: the job is
# idempotent, and the provider charges each reference at most once. Payments
# stuck for a long time are also reported, because they may need a person or
# the reconciliation module.
class SweepStuckPaymentsJob < ApplicationJob
  # A pending payment's job normally runs within seconds.
  PENDING_AFTER = 5.minutes
  # Longer than ProcessPaymentJob's full retry chain (about 6.5 minutes), so
  # a payment still working through its retries is left alone.
  PROCESSING_AFTER = 15.minutes
  # A payment that stays stuck is re-enqueued at most this often.
  RESWEEP_AFTER = 15.minutes
  REPORT_AFTER = 30.minutes
  BATCH_SIZE = 500

  class StuckPayment < StandardError; end

  queue_as :payments

  # Several workers can run a scheduler; Solid Queue enqueues each recurring
  # run once, and this keeps a slow sweep from overlapping the next one.
  limits_concurrency to: 1, key: ->(*) { "sweep_stuck_payments" }

  def perform
    stuck_payments.each { |payment| sweep(payment) }
  end

  private

  def stuck_payments
    now = Time.current
    overdue = Payment.where(status: "pending", created_at: ...now - PENDING_AFTER)
                     .or(Payment.where(status: "processing", processing_at: ...now - PROCESSING_AFTER))
    not_recently_swept = Payment.where(last_swept_at: nil)
                                .or(Payment.where(last_swept_at: ...now - RESWEEP_AFTER))

    overdue.and(not_recently_swept).order(:created_at).limit(BATCH_SIZE)
  end

  def sweep(payment)
    # The marker and the job commit together, like a payment and its job.
    Payment.transaction do
      payment.update_column(:last_swept_at, Time.current)
      ProcessPaymentJob.perform_later(payment)
    end
    report(payment) if stuck_since(payment) < REPORT_AFTER.ago
  end

  def report(payment)
    minutes = ((Time.current - stuck_since(payment)) / 60).floor
    error = StuckPayment.new("Payment #{payment.reference} has been #{payment.status} for #{minutes} minutes")
    Rails.error.report(error, handled: true, severity: :warning,
                              context: { payment_id: payment.id, reference: payment.reference,
                                         status: payment.status, stuck_minutes: minutes })
  end

  def stuck_since(payment)
    payment.processing? ? payment.processing_at : payment.created_at
  end
end
