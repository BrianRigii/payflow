module Api
  module V1
    # POST /api/v1/payments      create (Idempotency-Key required, ADR 0003)
    # GET  /api/v1/payments/:id  one of the merchant's payments
    # GET  /api/v1/payments      newest first, cursor-paginated
    class PaymentsController < ApplicationController
      DEFAULT_LIMIT = 25
      MAX_LIMIT = 100

      def create
        idempotency_key = request.headers["Idempotency-Key"]
        if idempotency_key.blank?
          return render_error :bad_request,
                              code: "idempotency_key_missing",
                              message: "Send an Idempotency-Key header, unique per payment and reused on retries."
        end

        payment, replayed = Payment.create_idempotently!(
          merchant: Current.merchant, idempotency_key: idempotency_key, params: payment_params
        )

        response.headers["Idempotent-Replayed"] = "true" if replayed
        render json: { data: PaymentSerializer.render(payment) }, status: replayed ? :ok : :created
      rescue Payment::IdempotencyKeyReused
        render_error :unprocessable_content,
                     code: "idempotency_key_reused",
                     message: "This Idempotency-Key was already used for a different payment request."
      rescue ActiveRecord::RecordInvalid => e
        render_validation_errors(e.record)
      end

      def show
        payment = Current.merchant.payments.find(params[:id])

        render json: { data: PaymentSerializer.render(payment) }
      end

      # Cursor pagination: an index seek on (merchant_id, id), stable while
      # new payments arrive. UUIDv7 ids are time-ordered, so ordering by id
      # is ordering by creation time (ADR 0002).
      def index
        limit = params.fetch(:limit, DEFAULT_LIMIT).to_i.clamp(1, MAX_LIMIT)

        scope = Current.merchant.payments.order(id: :desc)
        scope = scope.where(merchant_reference: params[:merchant_reference]) if params[:merchant_reference].present?
        if params[:starting_after].present?
          # Scoped find: a cursor from another merchant is a 404 (IDOR).
          cursor = Current.merchant.payments.find(params[:starting_after])
          scope = scope.where(id: ...cursor.id)
        end

        # Fetch one extra row to know whether another page exists, without
        # a separate COUNT query.
        payments = scope.limit(limit + 1).to_a
        has_more = payments.size > limit
        payments = payments.first(limit)

        render json: {
          data: payments.map { |payment| PaymentSerializer.render(payment) },
          meta: { has_more: has_more, next_cursor: has_more ? payments.last.id : nil }
        }
      end

      private

      # Only these fields come from the client; status, reference and the
      # rest are set by PayFlow.
      def payment_params
        params.expect(payment: %i[amount_minor currency merchant_reference description])
      end
    end
  end
end
