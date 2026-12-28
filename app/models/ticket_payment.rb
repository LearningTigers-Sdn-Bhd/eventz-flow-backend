class TicketPayment < ApplicationRecord
  belongs_to :ticket
  belongs_to :received_by, class_name: 'User', optional: true

  has_one_attached :payment_proof, dependent: :purge_later

  validates :amount, presence: true, numericality: { greater_than_or_equal_to: 0 }
  validates :status, inclusion: { in: %w[pending paid failed refunded] }

  scope :pending, -> { where(status: "pending") }
  scope :paid, -> { where(status: "paid") }
  scope :failed, -> { where(status: "failed") }

  # Ids of the tickets each gateway order charged for, keyed by order id. Kept
  # for every order, since an older one can still be paid after a newer is made.
  def order_ticket_ids
    gateway_response.is_a?(Hash) ? gateway_response.fetch('order_ticket_ids', {}) : {}
  end

  # Gateway responses replace each other, but the order record must survive.
  def replace_gateway_response(response, ticket_ids = order_ticket_ids)
    self.gateway_response = response.to_h.merge('order_ticket_ids' => ticket_ids)
  end

  def mark_as_paid!(payment_method: nil, gateway_response: nil)
    update!(
      status: "paid",
      paid_at: Time.current,
      payment_method: payment_method,
      gateway_response: gateway_response
    )
    ticket.update!(payment_status: "paid")
  end

  def mark_as_failed!(gateway_response: nil)
    update!(
      status: "failed",
      gateway_response: gateway_response
    )
    ticket.update!(payment_status: "failed")
  end

  def online_payment?
    gateway.present?
  end

  def cash_payment?
    payment_method == "cash"
  end
end
