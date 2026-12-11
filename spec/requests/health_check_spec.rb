require "rails_helper"

RSpec.describe "Health check", type: :request do
  describe "GET /up" do
    it "returns 200 when the app boots without exceptions" do
      get "/up"

      expect(response).to have_http_status(:ok)
    end

    it "tags every response with a request id for log tracing" do
      get "/up"

      expect(response.headers["X-Request-Id"]).to be_present
    end
  end
end
