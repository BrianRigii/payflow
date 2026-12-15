require "rails_helper"

RSpec.describe ErrorLogSubscriber do
  subject(:subscriber) { described_class.new }

  let(:error) { RuntimeError.new("connection refused") }

  it "is subscribed to Rails.error" do
    subscribers = Rails.error.instance_variable_get(:@subscribers)

    expect(subscribers).to include(an_instance_of(described_class))
  end

  it "logs handled errors at the reported severity, with their source" do
    expect(Rails.logger).to receive(:warn)
      .with("[Rails.error] redis_cache_store.active_support: RuntimeError: connection refused")

    subscriber.report(error, handled: true, severity: :warning, context: {}, source: "redis_cache_store.active_support")
  end

  it "maps :error severity to logger.error" do
    expect(Rails.logger).to receive(:error).with(/RuntimeError: connection refused/)

    subscriber.report(error, handled: true, severity: :error, context: {}, source: "application")
  end

  it "appends simple context values, so the log says which record is affected" do
    expect(Rails.logger).to receive(:warn)
      .with("[Rails.error] application: RuntimeError: connection refused (payment_id=0193-abc, attempts=5)")

    subscriber.report(error, handled: true, severity: :warning, source: "application",
                             context: { payment_id: "0193-abc", attempts: 5, job: Object.new, empty: nil })
  end

  # Unhandled exceptions are already logged with a backtrace by Rails
  # (request errors) and Active Job (job errors); logging them again here
  # would duplicate every entry.
  it "ignores unhandled errors" do
    expect(Rails.logger).not_to receive(:error)

    subscriber.report(error, handled: false, severity: :error, context: {}, source: "application.action_dispatch")
  end
end
