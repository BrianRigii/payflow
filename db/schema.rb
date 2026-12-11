# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_11_134750) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "api_keys", id: :uuid, default: -> { "uuidv7()" }, force: :cascade do |t|
    t.uuid "merchant_id", null: false
    t.string "name", null: false
    t.string "token_digest", null: false
    t.string "token_hint", null: false
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["merchant_id"], name: "index_api_keys_on_merchant_id"
    t.index ["token_digest"], name: "index_api_keys_on_token_digest", unique: true
  end

  create_table "merchants", id: :uuid, default: -> { "uuidv7()" }, force: :cascade do |t|
    t.string "name", null: false
    t.string "email", null: false
    t.string "status", default: "active", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_merchants_on_email", unique: true
    t.check_constraint "status::text = ANY (ARRAY['active'::character varying, 'suspended'::character varying]::text[])", name: "merchants_status_check"
  end

  create_table "payments", id: :uuid, default: -> { "uuidv7()" }, force: :cascade do |t|
    t.uuid "merchant_id", null: false
    t.string "reference", null: false
    t.string "merchant_reference"
    t.bigint "amount_minor", null: false
    t.string "currency", limit: 3, null: false
    t.string "description"
    t.string "status", default: "pending", null: false
    t.string "idempotency_key", null: false
    t.string "request_fingerprint", null: false
    t.string "failure_code"
    t.string "failure_message"
    t.datetime "processing_at"
    t.datetime "succeeded_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["merchant_id", "id"], name: "index_payments_on_merchant_id_and_id"
    t.index ["merchant_id", "idempotency_key"], name: "index_payments_on_merchant_id_and_idempotency_key", unique: true
    t.index ["merchant_id", "merchant_reference"], name: "index_payments_on_merchant_id_and_merchant_reference"
    t.index ["reference"], name: "index_payments_on_reference", unique: true
    t.check_constraint "amount_minor > 0", name: "payments_amount_positive"
    t.check_constraint "currency::text ~ '^[A-Z]{3}$'::text", name: "payments_currency_format"
    t.check_constraint "status::text = ANY (ARRAY['pending'::character varying, 'processing'::character varying, 'succeeded'::character varying, 'failed'::character varying]::text[])", name: "payments_status_check"
  end

  add_foreign_key "api_keys", "merchants"
  add_foreign_key "payments", "merchants"
end
