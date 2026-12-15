# The provider's id for the charge behind a payment, recorded when the
# payment becomes succeeded or failed. Support and reconciliation use it to
# match a payment with the provider's records (ADR 0007).
class AddProviderReferenceToPayments < ActiveRecord::Migration[8.1]
  def change
    add_column :payments, :provider_reference, :string
  end
end
