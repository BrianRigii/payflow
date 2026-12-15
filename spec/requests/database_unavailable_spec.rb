require "rails_helper"

# When the database can't be reached (refused connection, or every pooled
# connection busy), clients get the usual JSON error shape with a 503, which
# tells them the failure is temporary and the request is safe to retry later.
RSpec.describe "Database unavailable", type: :request do
  let(:api_key) { create(:api_key) }
  let(:headers) { { "Authorization" => "Bearer #{api_key.token}" } }

  before { headers } # Create the key while the database still "works".

  shared_examples "a 503 response" do
    it "returns 503 with a JSON error and a Retry-After header" do
      get "/api/v1/merchant", headers: headers

      expect(response).to have_http_status(:service_unavailable)
      expect(response.headers["Retry-After"]).to eq("5")
      expect(response.parsed_body).to eq(
        "error" => {
          "code" => "service_unavailable",
          "message" => "The service is temporarily unavailable. Please retry shortly."
        }
      )
    end

    it "reports the error so it reaches the logs and monitoring" do
      expect(Rails.error).to receive(:report).with(an_instance_of(error_class), handled: true, severity: :error)

      get "/api/v1/merchant", headers: headers
    end
  end

  context "when the connection is refused" do
    let(:error_class) { ActiveRecord::DatabaseConnectionError }

    before { allow(ApiKey).to receive(:authenticate).and_raise(error_class, "connection refused") }

    include_examples "a 503 response"
  end

  context "when the connection pool is exhausted" do
    let(:error_class) { ActiveRecord::ConnectionTimeoutError }

    before { allow(ApiKey).to receive(:authenticate).and_raise(error_class, "could not obtain a connection") }

    include_examples "a 503 response"
  end
end
