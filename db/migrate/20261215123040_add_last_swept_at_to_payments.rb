class AddLastSweptAtToPayments < ActiveRecord::Migration[8.1]
  def change
    # When SweepStuckPaymentsJob last re-enqueued this payment, so a payment
    # that stays stuck is retried every so often instead of on every sweep.
    add_column :payments, :last_swept_at, :datetime

    # A partial index: only unsettled payments are in it. Settled payments,
    # nearly all of the table over time, never enter the index, so it stays
    # small and the sweeper never scans them.
    add_index :payments, :created_at,
              where: "status IN ('pending', 'processing')",
              name: "index_payments_unsettled_on_created_at"
  end
end
