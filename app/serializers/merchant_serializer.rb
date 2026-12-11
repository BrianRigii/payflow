# The public shape of a merchant (explicit allow-list of fields).
class MerchantSerializer
  FIELDS = %i[id name email status created_at].freeze

  def self.render(merchant)
    merchant.slice(*FIELDS)
  end
end
