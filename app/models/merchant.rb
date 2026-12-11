class Merchant < ApplicationRecord
  # Stored as readable strings (not integers) and guarded by a database
  # check constraint. validate: true turns an unknown value into a
  # validation error instead of an ArgumentError.
  enum :status, { active: "active", suspended: "suspended" }, validate: true

  # Runs on assignment, so lookups and uniqueness checks see the same
  # canonical form the unique index stores.
  normalizes :email, with: ->(email) { email.strip.downcase }

  validates :name, presence: true, length: { maximum: 100 }
  validates :email, presence: true,
                    format: { with: URI::MailTo::EMAIL_REGEXP },
                    uniqueness: true
end
