FactoryBot.define do
  # reference and request_fingerprint are assigned by the model on create.
  factory :payment do
    merchant
    amount_minor { 150_000 } # KES 1,500.00
    currency { "KES" }
    sequence(:idempotency_key) { |n| "idem-key-#{n}" }

    # Later states are reached through the real transitions, so factory
    # payments can never be in a state the state machine couldn't produce.
    trait :processing do
      after(:create, &:start_processing!)
    end

    trait :succeeded do
      after(:create) do |payment|
        payment.start_processing!
        payment.succeed!
      end
    end

    trait :failed do
      after(:create) do |payment|
        payment.start_processing!
        payment.fail!(code: "insufficient_funds", message: "The payer has insufficient funds.")
      end
    end
  end
end
