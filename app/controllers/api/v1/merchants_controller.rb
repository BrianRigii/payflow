module Api
  module V1
    # POST /api/v1/merchants  registration, the only public endpoint (ADR 0001)
    # GET  /api/v1/merchant   the authenticated merchant's own profile
    class MerchantsController < ApplicationController
      allow_unauthenticated_access only: :create

      # Counters live in the Rails cache. With several app containers that
      # cache must be shared (Redis), or each container counts separately.
      # Behind a load balancer, request.remote_ip is only correct once the
      # proxy is trusted (Milestone 4).
      rate_limit to: 10, within: 1.hour, only: :create, with: -> {
        render_error :too_many_requests, code: "rate_limited",
                                         message: "Too many registration attempts. Try again later."
      }

      def create
        merchant = Merchant.new(merchant_params)
        api_key = merchant.api_keys.build(name: "Default")

        # Saves merchant and key in one transaction: a merchant without a
        # key could never authenticate, so both are created or neither.
        if merchant.save
          render json: { data: merchant_json(merchant).merge(api_key: new_api_key_json(api_key)) },
                 status: :created
        else
          render_validation_errors(merchant)
        end
      rescue ActiveRecord::RecordNotUnique
        # Two simultaneous registrations passed validation; the unique
        # index stopped the second one.
        merchant.errors.add(:email, :taken)
        render_validation_errors(merchant)
      end

      def show
        render json: { data: merchant_json(Current.merchant) }
      end

      private

      # Rails 8 params.expect: only name and email are accepted. status and
      # anything else in the body is dropped (mass-assignment protection).
      # A flat JSON body is wrapped under "merchant" automatically.
      def merchant_params
        params.expect(merchant: [ :name, :email ])
      end

      def merchant_json(merchant)
        merchant.slice(:id, :name, :email, :status, :created_at)
      end

      # The only response that ever contains a raw key.
      def new_api_key_json(api_key)
        api_key.slice(:id, :name, :token_hint).merge(token: api_key.token)
      end
    end
  end
end
