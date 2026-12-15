# Writes errors reported through Rails.error to the application log.
#
# Rails.error.report delivers only to subscribers, and a new app has none, so
# handled errors (the 503 for a lost database connection, a cache store that
# can't reach Valkey) would otherwise leave no trace. Logs go to STDOUT and on
# to Docker and, later, CloudWatch. An error-tracking service can subscribe
# alongside this one.
class ErrorLogSubscriber
  LEVELS = { error: :error, warning: :warn, info: :info }.freeze

  def report(error, handled:, severity:, context:, source: nil)
    # Unhandled errors are already logged, with a backtrace, by Rails and Active Job.
    return unless handled

    level = LEVELS.fetch(severity, :error)
    Rails.logger.public_send(level, "[Rails.error] #{source}: #{error.class}: #{error.message}#{details(context)}")
  end

  private

  # Context identifies what was affected (payment_id: ...). Rails also merges
  # in objects such as the current job or controller; only plain values are
  # worth a log line.
  def details(context)
    pairs = context.filter_map do |key, value|
      "#{key}=#{value}" if value.is_a?(String) || value.is_a?(Numeric) || value.is_a?(Symbol)
    end
    pairs.empty? ? "" : " (#{pairs.join(", ")})"
  end
end

Rails.error.subscribe(ErrorLogSubscriber.new)
