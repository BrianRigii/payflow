# One error shape for every endpoint:
#
#   { "error": { "code": "validation_failed", "message": "...", "details": {...} } }
#
# "code" is stable and machine-readable (clients branch on it); "message"
# is for humans and may change; "details" is optional.
module ErrorRendering
  extend ActiveSupport::Concern

  included do
    # Raised by scoped finds such as Current.merchant.api_keys.find(id).
    # The message never says whether the record exists for someone else.
    rescue_from ActiveRecord::RecordNotFound do
      render_error :not_found, code: "not_found", message: "The requested resource was not found."
    end

    rescue_from ActionController::ParameterMissing do
      render_error :bad_request, code: "bad_request", message: "The request body is missing required fields."
    end
  end

  private

  def render_error(status, code:, message:, details: nil)
    error = { code: code, message: message }
    error[:details] = details if details
    render json: { error: error }, status: status
  end

  def render_validation_errors(record)
    render_error :unprocessable_content,
                 code: "validation_failed",
                 message: "The request could not be processed.",
                 details: record.errors.to_hash
  end
end
