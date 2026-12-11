# API key authentication (ADR 0001).
#
# Included in ApplicationController, so every endpoint requires a valid key
# unless a controller explicitly opts out with allow_unauthenticated_access.
# Secure by default: forgetting a line can't make an endpoint public.
module Authenticatable
  extend ActiveSupport::Concern
  include ActionController::HttpAuthentication::Token::ControllerMethods

  included do
    before_action :authenticate_merchant!
  end

  class_methods do
    def allow_unauthenticated_access(**options)
      skip_before_action :authenticate_merchant!, **options
    end
  end

  private

  def authenticate_merchant!
    # Parses "Authorization: Bearer <key>"; the block only runs when a
    # Bearer/Token credential is present.
    api_key = authenticate_with_http_token { |token, _options| ApiKey.authenticate(token) }

    if api_key
      api_key.record_usage!
      Current.api_key = api_key
      Current.merchant = api_key.merchant
    else
      # Same response for missing, unknown, revoked and suspended, so the
      # caller can't learn which case applied.
      response.headers["WWW-Authenticate"] = 'Bearer realm="PayFlow"'
      render_error :unauthorized,
                   code: "unauthorized",
                   message: "A valid API key is required. Send it as 'Authorization: Bearer <key>'."
    end
  end
end
