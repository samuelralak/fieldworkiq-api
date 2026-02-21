Rails.application.routes.draw do
  namespace :api do
    namespace :v1 do
      resources :chats, only: [:create, :show] do
        resources :messages, only: [:create]
      end
    end
  end

  get "up" => "rails/health#show", as: :rails_health_check
end
