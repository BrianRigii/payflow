# A charge as the simulated provider records it (ADR 0007). Only
# PaymentProvider::Simulated writes these rows.
class SimulatedProviderCharge < ApplicationRecord
  OUTCOMES = %w[approved declined].freeze

  validates :reference, :amount_minor, :currency, presence: true
  validates :outcome, inclusion: { in: OUTCOMES }, allow_nil: true

  def decided?
    outcome.present?
  end
end
