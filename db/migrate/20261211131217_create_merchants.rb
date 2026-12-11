class CreateMerchants < ActiveRecord::Migration[8.1]
  def change
    # uuidv7(): time-ordered UUIDs from PostgreSQL 18 (ADR 0002).
    create_table :merchants, id: :uuid, default: -> { "uuidv7()" } do |t|
      t.string :name, null: false
      t.string :email, null: false
      t.string :status, null: false, default: "active"

      t.timestamps
    end

    # Emails are normalised to lowercase in the model, so a plain unique
    # index enforces case-insensitive uniqueness, even under race conditions.
    add_index :merchants, :email, unique: true

    add_check_constraint :merchants, "status IN ('active', 'suspended')",
                         name: "merchants_status_check"
  end
end
