class ApplicationController < ActionController::API
  # Order matters: Authenticatable renders errors via ErrorRendering.
  include ErrorRendering
  include Authenticatable
end
