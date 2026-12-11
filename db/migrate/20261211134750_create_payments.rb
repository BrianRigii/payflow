class CreatePayments < ActiveRecord::Migration[8.1]
  def change
    # uuidv7(): time-ordered UUIDs from PostgreSQL 18 (ADR 0002).
    create_table :payments, id: :uuid, default: -> { "uuidv7()" } do |t|
      # index: false because the composite (merchant_id, id) index below
      # also serves every lookup by merchant_id alone.
      t.references :merchant, null: false, foreign_key: true, type: :uuid, index: false

      # Human-friendly PF + 10 Crockford base32 characters (ADR 0003).
      t.string :reference, null: false
      # The merchant's own order id: searchable, deliberately not unique.
      t.string :merchant_reference

      # Integer minor units + ISO 4217 code, never floats (ADR 0004).
      t.bigint :amount_minor, null: false
      t.string :currency, null: false, limit: 3
      t.string :description

      t.string :status, null: false, default: "pending"

      # Idempotency (ADR 0003): the client's key and a SHA-256 of the
      # request fields, to tell a safe retry from a reused key.
      t.string :idempotency_key, null: false
      t.string :request_fingerprint, null: false

      t.string :failure_code
      t.string :failure_message
      t.datetime :processing_at
      t.datetime :succeeded_at
      t.datetime :failed_at

      t.timestamps
    end

    add_index :payments, :reference, unique: true
    # The guarantee behind idempotency: one payment per key per merchant,
    # enforced atomically even for simultaneous retries.
    add_index :payments, %i[merchant_id idempotency_key], unique: true
    # Cursor pagination: WHERE merchant_id = ? AND id < ? ORDER BY id DESC.
    add_index :payments, %i[merchant_id id]
    add_index :payments, %i[merchant_id merchant_reference]

    add_check_constraint :payments, "amount_minor > 0", name: "payments_amount_positive"
    add_check_constraint :payments, "currency ~ '^[A-Z]{3}$'", name: "payments_currency_format"
    add_check_constraint :payments,
                         "status IN ('pending', 'processing', 'succeeded', 'failed')",
                         name: "payments_status_check"
  end
end
