require "rails_helper"

# Authentication is enforced for every endpoint by ApplicationController.
# GET /api/v1/merchant (the caller's own profile) is the simplest
# authenticated endpoint, so it stands in for all of them here.
RSpec.describe "API authentication", type: :request do
  let(:api_key) { create(:api_key) }

  def get_profile(headers = {})
    get "/api/v1/merchant", headers: headers
  end

  def bearer(token)
    { "Authorization" => "Bearer #{token}" }
  end

  shared_examples "an unauthenticated request" do
    it "returns 401 with a Bearer challenge and a JSON error" do
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["WWW-Authenticate"]).to eq('Bearer realm="PayFlow"')
      expect(response.parsed_body).to eq(
        "error" => {
          "code" => "unauthorized",
          "message" => "A valid API key is required. Send it as 'Authorization: Bearer <key>'."
        }
      )
    end
  end

  context "with a valid API key" do
    it "returns the authenticated merchant's profile" do
      get_profile(bearer(api_key.token))

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to include(
        "id" => api_key.merchant.id,
        "name" => api_key.merchant.name,
        "email" => api_key.merchant.email,
        "status" => "active"
      )
    end

    it "records that the key was used" do
      expect { get_profile(bearer(api_key.token)) }
        .to change { api_key.reload.last_used_at }.from(nil)
    end
  end

  context "without an Authorization header" do
    before { get_profile }

    it_behaves_like "an unauthenticated request"
  end

  context "with a non-Bearer scheme" do
    before { get_profile("Authorization" => "Basic #{Base64.strict_encode64('user:pass')}") }

    it_behaves_like "an unauthenticated request"
  end

  context "with an unknown key" do
    before { get_profile(bearer("pf_test_#{'x' * 32}")) }

    it_behaves_like "an unauthenticated request"
  end

  context "with a revoked key" do
    before { get_profile(bearer(create(:api_key, :revoked).token)) }

    it_behaves_like "an unauthenticated request"
  end

  context "when the merchant is suspended" do
    before { get_profile(bearer(create(:api_key, merchant: create(:merchant, :suspended)).token)) }

    # Identical to an unknown key, so callers cannot probe account state.
    it_behaves_like "an unauthenticated request"
  end
end
