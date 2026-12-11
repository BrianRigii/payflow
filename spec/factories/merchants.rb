FactoryBot.define do
  factory :merchant do
    name { "Duka Supplies" }
    # sequence keeps emails unique when a test creates several merchants
    sequence(:email) { |n| "ops#{n}@duka.example" }

    trait :suspended do
      status { "suspended" }
    end
  end
end
