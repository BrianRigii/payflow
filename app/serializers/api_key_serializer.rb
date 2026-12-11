# The public shape of an API key. Explicit allow-list: a column added to
# api_keys later (e.g. token_digest) never leaks unless added here.
class ApiKeySerializer
  FIELDS = %i[id name token_hint created_at last_used_at revoked_at].freeze

  # include_token is only for the response that creates the key: the raw
  # key exists in memory then, and never again.
  def self.render(api_key, include_token: false)
    json = api_key.slice(*FIELDS)
    json[:token] = api_key.token if include_token
    json
  end
end
