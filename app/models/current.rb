# Per-request state. Rails resets these attributes automatically at the
# start and end of every request (and job), so one merchant's identity can
# never leak into another merchant's request on the same thread.
class Current < ActiveSupport::CurrentAttributes
  attribute :api_key, :merchant
end
