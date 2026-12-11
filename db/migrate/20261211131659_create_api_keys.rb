class CreateApiKeys < ActiveRecord::Migration[8.1]
  def change
    # uuidv7(): time-ordered UUIDs from PostgreSQL 18 (ADR 0002).
    create_table :api_keys, id: :uuid, default: -> { "uuidv7()" } do |t|
      # Foreign key: Postgres refuses keys for merchants that don't exist
      # and refuses to delete a merchant that still has keys.
      t.references :merchant, null: false, foreign_key: true, type: :uuid
      t.string :name, null: false
      # SHA-256 hex digest of the key; the key itself is never stored (ADR 0001).
      t.string :token_digest, null: false
      # Last 4 characters, so merchants can tell keys apart.
      t.string :token_hint, null: false
      t.datetime :last_used_at
      t.datetime :revoked_at

      t.timestamps
    end

    # Every authenticated request looks a key up by digest: one indexed query.
    add_index :api_keys, :token_digest, unique: true
  end
end
