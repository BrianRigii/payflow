require "rails_helper"

RSpec.describe "Payments API", type: :request do
  let(:merchant) { create(:merchant) }
  let(:api_key) { create(:api_key, merchant: merchant) }
  let(:auth) { { "Authorization" => "Bearer #{api_key.token}" } }
  let(:body) { { amount_minor: 150_000, currency: "KES", merchant_reference: "ORDER-1", description: "2 bags of rice" } }

  def create_payment(params: body, key: "key-1", headers: auth)
    headers = headers.merge("Idempotency-Key" => key) if key
    post "/api/v1/payments", params: params, headers: headers, as: :json
  end

  def data
    response.parsed_body["data"]
  end

  it "requires authentication" do
    create_payment(headers: {})

    expect(response).to have_http_status(:unauthorized)
  end

  describe "POST /api/v1/payments" do
    it "creates a pending payment and returns 201" do
      expect { create_payment }.to change(merchant.payments, :count).by(1)

      expect(response).to have_http_status(:created)
      expect(response.headers["Idempotent-Replayed"]).to be_nil
      expect(data).to include(
        "amount_minor" => 150_000,
        "currency" => "KES",
        "merchant_reference" => "ORDER-1",
        "description" => "2 bags of rice",
        "status" => "pending"
      )
      expect(data["reference"]).to match(/\APF[0-9A-HJKMNP-TV-Z]{10}\z/)
    end

    it "returns only public fields" do
      create_payment

      expect(data.keys).to contain_exactly(
        "id", "reference", "merchant_reference", "amount_minor", "currency", "description", "status",
        "failure_code", "failure_message", "created_at", "processing_at", "succeeded_at", "failed_at"
      )
    end

    describe "idempotency (ADR 0003)" do
      it "requires an Idempotency-Key header" do
        expect { create_payment(key: nil) }.not_to change(Payment, :count)

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body.dig("error", "code")).to eq("idempotency_key_missing")
      end

      it "replays a retried request instead of creating a second payment" do
        create_payment
        original_id = data["id"]

        expect { create_payment }.not_to change(Payment, :count)

        expect(response).to have_http_status(:ok)
        expect(response.headers["Idempotent-Replayed"]).to eq("true")
        expect(data["id"]).to eq(original_id)
      end

      it "returns the payment's current state on replay" do
        create_payment
        Payment.find(data["id"]).start_processing!

        create_payment

        expect(data["status"]).to eq("processing")
      end

      it "rejects the same key with a different request" do
        create_payment

        create_payment(params: body.merge(amount_minor: 999))

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body.dig("error", "code")).to eq("idempotency_key_reused")
      end
    end

    describe "validation" do
      it "returns 422 with field errors" do
        create_payment(params: { amount_minor: -5, currency: "EUR" })

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body.dig("error", "details")).to include(
          "amount_minor" => [ "must be greater than 0" ],
          "currency" => [ "is not supported" ]
        )
      end

      it "rejects fractional minor units such as a decimal amount" do
        create_payment(params: body.merge(amount_minor: 1500.5))

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body.dig("error", "details", "amount_minor")).to eq([ "must be an integer" ])
      end

      it "ignores fields the client may not set" do
        create_payment(params: body.merge(status: "succeeded", reference: "PFHACKED0000"))

        expect(data["status"]).to eq("pending")
        expect(data["reference"]).not_to eq("PFHACKED0000")
      end

      it "returns 400 without a request body" do
        post "/api/v1/payments", headers: auth.merge("Idempotency-Key" => "key-1"), as: :json

        expect(response).to have_http_status(:bad_request)
      end
    end
  end

  describe "GET /api/v1/payments/:id" do
    it "returns the merchant's payment" do
      payment = create(:payment, merchant: merchant)

      get "/api/v1/payments/#{payment.id}", headers: auth

      expect(response).to have_http_status(:ok)
      expect(data["id"]).to eq(payment.id)
    end

    it "returns 404 for another merchant's payment (IDOR)" do
      foreign = create(:payment)

      get "/api/v1/payments/#{foreign.id}", headers: auth

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body.dig("error", "code")).to eq("not_found")
    end
  end

  describe "GET /api/v1/payments" do
    def list(**query)
      get "/api/v1/payments", params: query, headers: auth
    end

    it "lists only the merchant's payments, newest first" do
      older = create(:payment, merchant: merchant)
      newer = create(:payment, merchant: merchant)
      create(:payment) # another merchant's

      list

      expect(data.pluck("id")).to eq([ newer.id, older.id ])
    end

    it "pages through results with a cursor, without gaps or duplicates" do
      created = create_list(:payment, 5, merchant: merchant).reverse # newest first

      seen = []
      cursor = nil
      3.times do
        list(limit: 2, starting_after: cursor)
        seen.concat(data.pluck("id"))
        cursor = response.parsed_body.dig("meta", "next_cursor")
      end

      expect(seen).to eq(created.map(&:id))
      expect(response.parsed_body["meta"]).to eq("has_more" => false, "next_cursor" => nil)
    end

    it "keeps pages stable when new payments arrive while paging" do
      create_list(:payment, 3, merchant: merchant)
      list(limit: 2)
      first_page = data.pluck("id")
      cursor = response.parsed_body.dig("meta", "next_cursor")

      create(:payment, merchant: merchant) # arrives mid-pagination
      list(limit: 2, starting_after: cursor)

      # Offset paging would now repeat an item; the cursor does not.
      expect(data.pluck("id") & first_page).to be_empty
      expect(data.size).to eq(1)
    end

    it "clamps the page size to between 1 and 100" do
      create_list(:payment, 2, merchant: merchant)

      list(limit: 0)
      expect(data.size).to eq(1)

      list(limit: 1000)
      expect(data.size).to eq(2)
    end

    it "filters by merchant_reference" do
      match = create(:payment, merchant: merchant, merchant_reference: "ORDER-7")
      create(:payment, merchant: merchant, merchant_reference: "ORDER-8")

      list(merchant_reference: "ORDER-7")

      expect(data.pluck("id")).to eq([ match.id ])
    end

    it "returns 404 for a cursor that is not one of the merchant's payments" do
      list(starting_after: create(:payment).id)

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body.dig("error", "code")).to eq("not_found")
    end
  end
end
