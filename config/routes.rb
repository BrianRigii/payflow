Rails.application.routes.draw do
  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check

  # Versioned in the URL so v2 can change contracts without breaking
  # merchants still integrated against v1.
  namespace :api do
    namespace :v1 do
      resources :merchants, only: :create # POST /api/v1/merchants
      resource :merchant, only: :show     # GET  /api/v1/merchant (singular: "me")
      resources :api_keys, only: %i[index create destroy]
      resources :payments, only: %i[index show create]
    end
  end

  # Defines the root path route ("/")
  # root "posts#index"
end
