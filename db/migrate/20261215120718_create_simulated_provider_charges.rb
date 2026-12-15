# The simulated payment provider's own records (ADR 0007). They play the part
# of an external provider's database: PayFlow reaches them only through
# PaymentProvider::Simulated, and the reconciliation module will compare
# them with our payments.
class CreateSimulatedProviderCharges < ActiveRecord::Migration[8.1]
  def change
    create_table :simulated_provider_charges, id: :uuid, default: -> { "uuidv7()" } do |t|
      # PayFlow's payment reference, used as the provider's idempotency key.
      t.string :reference, null: false
      t.bigint :amount_minor, null: false
      t.string :currency, null: false, limit: 3

      # NULL until the provider has decided (it may be "unavailable" first).
      t.string :outcome
      t.string :decline_code
      t.string :provider_reference
      t.datetime :decided_at

      # Every request for this reference, including failed ones.
      t.integer :request_count, null: false, default: 0

      t.timestamps
    end

    add_index :simulated_provider_charges, :reference, unique: true
    add_index :simulated_provider_charges, :provider_reference, unique: true
    add_check_constraint :simulated_provider_charges,
                         "outcome IS NULL OR outcome IN ('approved', 'declined')",
                         name: "simulated_provider_charges_outcome_check"
  end
end
