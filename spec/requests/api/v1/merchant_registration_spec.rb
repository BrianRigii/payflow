require "rails_helper"

RSpec.describe "Merchant registration", type: :request do
  let(:valid_params) { { name: "Duka Supplies", email: "ops@duka.example" } }

  def register(params)
    post "/api/v1/merchants", params: params, as: :json
  end

  context "with valid details" do
    it "creates the merchant and its first API key" do
      expect { register(valid_params) }
        .to change(Merchant, :count).by(1)
        .and change(ApiKey, :count).by(1)

      expect(response).to have_http_status(:created)
    end

    it "returns the merchant and the raw key, once" do
      register(valid_params)

      data = response.parsed_body["data"]
      expect(data).to include("name" => "Duka Supplies", "email" => "ops@duka.example", "status" => "active")
      expect(data["api_key"]["token"]).to match(/\Apf_test_\w{32}\z/)
      expect(data["api_key"]["token_hint"]).to eq(data["api_key"]["token"].last(4))
    end

    it "returns a key that authenticates immediately" do
      register(valid_params)
      token = response.parsed_body.dig("data", "api_key", "token")

      get "/api/v1/merchant", headers: { "Authorization" => "Bearer #{token}" }

      expect(response).to have_http_status(:ok)
    end

    it "ignores attempts to set the status" do
      register(valid_params.merge(status: "suspended"))

      expect(Merchant.last).to be_active
    end
  end

  context "with invalid details" do
    it "returns 422 with field errors and creates nothing" do
      expect { register(name: "", email: "not-an-email") }
        .not_to change(Merchant, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include(
        "code" => "validation_failed",
        "details" => {
          "name" => [ "can't be blank" ],
          "email" => [ "is invalid" ]
        }
      )
    end

    it "rejects an email that is already registered, in any case" do
      create(:merchant, email: "ops@duka.example")

      register(valid_params.merge(email: "OPS@Duka.example"))

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "details", "email")).to eq([ "has already been taken" ])
    end
  end

  context "without a request body" do
    it "returns 400 with a JSON error" do
      post "/api/v1/merchants", as: :json

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body.dig("error", "code")).to eq("bad_request")
    end
  end

  context "when one client registers too often" do
    it "returns 429 after 10 attempts in an hour" do
      10.times { |i| register(valid_params.merge(email: "ops#{i}@duka.example")) }
      expect(response).to have_http_status(:created)

      register(valid_params.merge(email: "one-more@duka.example"))

      expect(response).to have_http_status(:too_many_requests)
      expect(response.parsed_body.dig("error", "code")).to eq("rate_limited")
    end
  end
end
