class Merchant < ApplicationRecord
  # Keys are revoked, never deleted (audit trail), so a merchant with keys
  # cannot be destroyed. The foreign key enforces the same in Postgres.
  has_many :api_keys, dependent: :restrict_with_exception
  # Financial records are never deleted with their merchant.
  has_many :payments, dependent: :restrict_with_exception

  # Stored as readable strings (not integers) and guarded by a database
  # check constraint. validate: true turns an unknown value into a
  # validation error instead of an ArgumentError.
  enum :status, { active: "active", suspended: "suspended" }, validate: true

  # Runs on assignment, so lookups and uniqueness checks see the same
  # canonical form the unique index stores.
  normalizes :email, with: ->(email) { email.strip.downcase }

  class LastActiveKeyError < StandardError; end

  validates :name, presence: true, length: { maximum: 100 }
  validates :email, presence: true,
                    format: { with: URI::MailTo::EMAIL_REGEXP },
                    uniqueness: true

  # Revoking the last active key would lock the merchant out for good
  # (there is no recovery flow), so it is refused.
  #
  # with_lock (SELECT ... FOR UPDATE on this merchant's row) serialises
  # revocations per merchant: without it, two simultaneous requests could
  # each see "another key is still active" and revoke the last two keys.
  def revoke_api_key!(api_key)
    with_lock do
      if !api_key.revoked? && api_keys.active.where.not(id: api_key.id).none?
        raise LastActiveKeyError
      end

      api_key.revoke!
    end
  end
end
