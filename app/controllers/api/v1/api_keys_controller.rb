module Api
  module V1
    # GET    /api/v1/api_keys      list the merchant's keys (hints only)
    # POST   /api/v1/api_keys      create a key; the raw key is returned once
    # DELETE /api/v1/api_keys/:id  revoke a key (kept for the audit trail)
    class ApiKeysController < ApplicationController
      def index
        api_keys = Current.merchant.api_keys.order(:created_at)

        render json: { data: api_keys.map { |key| ApiKeySerializer.render(key) } }
      end

      def create
        api_key = Current.merchant.api_keys.build(api_key_params)

        if api_key.save
          render json: { data: ApiKeySerializer.render(api_key, include_token: true) }, status: :created
        else
          render_validation_errors(api_key)
        end
      end

      def destroy
        # Scoped through the current merchant: another merchant's key is
        # "not found" (404), exactly like a key that doesn't exist (IDOR).
        api_key = Current.merchant.api_keys.find(params[:id])
        Current.merchant.revoke_api_key!(api_key)

        render json: { data: ApiKeySerializer.render(api_key) }
      rescue Merchant::LastActiveKeyError
        render_error :unprocessable_content,
                     code: "last_active_key",
                     message: "This is your last active API key. Create a new key before revoking it."
      end

      private

      def api_key_params
        params.expect(api_key: [ :name ])
      end
    end
  end
end
