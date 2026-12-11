require "rails_helper"

RSpec.describe ApiKey, type: :model do
  describe "key generation on create" do
    let(:api_key) { create(:api_key) }

    it "generates a pf_test_ key with 32 base58 characters" do
      # base58: no 0, O, I or l, so keys survive being read aloud or retyped
      expect(api_key.token).to match(/\Apf_test_[1-9A-HJ-NP-Za-km-z]{32}\z/)
    end

    it "stores the SHA-256 digest of the key" do
      expect(api_key.token_digest).to eq(Digest::SHA256.hexdigest(api_key.token))
    end

    it "never persists the raw key in any column" do
      stored_values = api_key.reload.attributes.values.join(" ")

      expect(stored_values).not_to include(api_key.token)
    end

    it "cannot reveal the raw key once loaded from the database" do
      expect(ApiKey.find(api_key.id).token).to be_nil
    end

    it "stores the last 4 characters as a hint" do
      expect(api_key.token_hint).to eq(api_key.token.last(4))
    end

    it "generates a different key every time" do
      tokens = create_list(:api_key, 3).map(&:token)

      expect(tokens.uniq.size).to eq(3)
    end

    it "does not allow the digest to change after creation" do
      expect { api_key.token_digest = Digest::SHA256.hexdigest("other") }
        .to raise_error(ActiveRecord::ReadonlyAttributeError)
    end
  end

  describe "validations" do
    it "requires a name" do
      expect(build(:api_key, name: "")).not_to be_valid
    end

    it "requires a merchant" do
      expect(build(:api_key, merchant: nil)).not_to be_valid
    end

    it "is listed under its merchant" do
      api_key = create(:api_key)

      expect(api_key.merchant.api_keys).to contain_exactly(api_key)
    end
  end

  describe ".authenticate" do
    it "returns the key for a valid token" do
      api_key = create(:api_key)

      expect(described_class.authenticate(api_key.token)).to eq(api_key)
    end

    it "returns nil for an unknown token" do
      create(:api_key)

      expect(described_class.authenticate("pf_test_#{'x' * 32}")).to be_nil
    end

    it "returns nil for a missing token" do
      expect(described_class.authenticate(nil)).to be_nil
      expect(described_class.authenticate("")).to be_nil
    end

    it "returns nil for a revoked key" do
      api_key = create(:api_key, :revoked)

      expect(described_class.authenticate(api_key.token)).to be_nil
    end

    it "returns nil when the merchant is suspended" do
      api_key = create(:api_key, merchant: create(:merchant, :suspended))

      expect(described_class.authenticate(api_key.token)).to be_nil
    end
  end

  describe "#revoke!" do
    it "marks the key revoked so it no longer authenticates" do
      api_key = create(:api_key)

      api_key.revoke!

      expect(api_key).to be_revoked
      expect(described_class.authenticate(api_key.token)).to be_nil
    end

    it "keeps the original revocation time when revoked twice" do
      api_key = create(:api_key, :revoked)

      expect { api_key.revoke! }.not_to change { api_key.reload.revoked_at }
    end
  end

  describe "#record_usage!" do
    let(:api_key) { create(:api_key) }

    it "records the first use" do
      freeze_time do
        api_key.record_usage!

        expect(api_key.reload.last_used_at).to eq(Time.current)
      end
    end

    it "skips the database write if used within the last minute" do
      api_key.record_usage!

      travel 30.seconds do
        expect { api_key.record_usage! }.not_to change { api_key.reload.last_used_at }
      end
    end

    it "records again once a minute has passed" do
      api_key.record_usage!

      travel 61.seconds do
        expect { api_key.record_usage! }.to change { api_key.reload.last_used_at }
      end
    end
  end
end
