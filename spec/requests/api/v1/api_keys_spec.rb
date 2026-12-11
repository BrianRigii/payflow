require "rails_helper"

RSpec.describe "API key management", type: :request do
  let(:merchant) { create(:merchant) }
  let!(:current_key) { create(:api_key, merchant: merchant, name: "Current") }
  let(:auth) { { "Authorization" => "Bearer #{current_key.token}" } }

  it "requires authentication" do
    get "/api/v1/api_keys"

    expect(response).to have_http_status(:unauthorized)
  end

  describe "GET /api/v1/api_keys" do
    it "lists the merchant's keys, including revoked ones, oldest first" do
      revoked = create(:api_key, :revoked, merchant: merchant, name: "Old")

      get "/api/v1/api_keys", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"].pluck("id")).to eq([ current_key.id, revoked.id ])
    end

    it "never exposes the key or its digest" do
      get "/api/v1/api_keys", headers: auth

      key = response.parsed_body["data"].first
      expect(key.keys).to contain_exactly("id", "name", "token_hint", "created_at", "last_used_at", "revoked_at")
      expect(response.body).not_to include(current_key.token, current_key.token_digest)
    end

    it "does not list other merchants' keys" do
      create(:api_key, name: "Someone else's")

      get "/api/v1/api_keys", headers: auth

      expect(response.parsed_body["data"].pluck("name")).to eq([ "Current" ])
    end
  end

  describe "POST /api/v1/api_keys" do
    it "creates a key and returns the raw key once" do
      expect { post "/api/v1/api_keys", params: { name: "CI pipeline" }, headers: auth, as: :json }
        .to change(merchant.api_keys, :count).by(1)

      expect(response).to have_http_status(:created)
      data = response.parsed_body["data"]
      expect(data["name"]).to eq("CI pipeline")
      expect(data["token"]).to start_with("pf_test_")
    end

    it "returns a key that authenticates" do
      post "/api/v1/api_keys", params: { name: "CI pipeline" }, headers: auth, as: :json
      new_token = response.parsed_body.dig("data", "token")

      get "/api/v1/merchant", headers: { "Authorization" => "Bearer #{new_token}" }

      expect(response).to have_http_status(:ok)
    end

    it "returns 422 when the name is blank" do
      post "/api/v1/api_keys", params: { name: "" }, headers: auth, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "details", "name")).to eq([ "can't be blank" ])
    end
  end

  describe "DELETE /api/v1/api_keys/:id" do
    let!(:other_key) { create(:api_key, merchant: merchant, name: "Other") }

    it "revokes the key so it stops authenticating" do
      delete "/api/v1/api_keys/#{other_key.id}", headers: auth

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.dig("data", "revoked_at")).to be_present
      expect(ApiKey.authenticate(other_key.token)).to be_nil
    end

    it "allows revoking the key used for the request while another stays active (rotation)" do
      delete "/api/v1/api_keys/#{current_key.id}", headers: auth

      expect(response).to have_http_status(:ok)
      expect(current_key.reload).to be_revoked
    end

    it "refuses to revoke the merchant's last active key" do
      other_key.revoke!

      delete "/api/v1/api_keys/#{current_key.id}", headers: auth

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body.dig("error", "code")).to eq("last_active_key")
      expect(current_key.reload).not_to be_revoked
    end

    it "is idempotent for an already revoked key" do
      other_key.revoke!
      revoked_at = other_key.reload.revoked_at

      delete "/api/v1/api_keys/#{other_key.id}", headers: auth

      expect(response).to have_http_status(:ok)
      expect(other_key.reload.revoked_at).to eq(revoked_at)
    end

    # IDOR: a valid id belonging to another merchant must behave exactly
    # like an id that does not exist.
    it "returns 404 for another merchant's key and leaves it active" do
      foreign_key = create(:api_key)

      delete "/api/v1/api_keys/#{foreign_key.id}", headers: auth

      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body.dig("error", "code")).to eq("not_found")
      expect(foreign_key.reload).not_to be_revoked
    end

    it "returns 404 for an id that does not exist or is not a UUID" do
      # Checking the error code, not just the status, proves the 404 comes
      # from our scoped find and not from a missing route.
      delete "/api/v1/api_keys/01a26547-0000-7000-8000-000000000000", headers: auth
      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body.dig("error", "code")).to eq("not_found")

      delete "/api/v1/api_keys/not-a-uuid", headers: auth
      expect(response).to have_http_status(:not_found)
      expect(response.parsed_body.dig("error", "code")).to eq("not_found")
    end
  end
end
