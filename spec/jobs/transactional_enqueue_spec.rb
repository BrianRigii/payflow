require "rails_helper"

# ADR 0005: Solid Queue keeps jobs in the main database so a record and the
# job that processes it commit together, or not at all. That only holds while
# perform_later writes the job immediately, inside the caller's transaction.
# With enqueue_after_transaction_commit = true, Rails would defer the enqueue
# until after COMMIT and reopen the crash window between the two.
RSpec.describe "Transactional job enqueueing (ADR 0005)" do
  let(:probe_job) do
    stub_const("TransactionProbeJob", Class.new(ApplicationJob) { def perform; end })
  end

  # The test environment uses the :test adapter; these examples need the real
  # Solid Queue tables.
  around do |example|
    original = ActiveJob::Base.queue_adapter
    ActiveJob::Base.queue_adapter = :solid_queue
    example.run
  ensure
    ActiveJob::Base.queue_adapter = original
  end

  it "keeps enqueue_after_transaction_commit disabled" do
    expect(ActiveJob::Base.enqueue_after_transaction_commit).to be(false)
  end

  it "writes the job inside the open transaction" do
    ActiveRecord::Base.transaction(requires_new: true) do
      probe_job.perform_later

      expect(SolidQueue::Job.where(class_name: "TransactionProbeJob").count).to eq(1)
    end
  end

  it "discards the job when the transaction rolls back" do
    ActiveRecord::Base.transaction(requires_new: true) do
      probe_job.perform_later
      raise ActiveRecord::Rollback
    end

    expect(SolidQueue::Job.where(class_name: "TransactionProbeJob")).to be_empty
  end
end
