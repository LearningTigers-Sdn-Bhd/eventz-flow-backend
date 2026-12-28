require 'rails_helper'

# A payment may only mark the tickets its order charged for.
RSpec.describe 'V1::Public::Payments order coverage', type: :request do
  let(:event) { create(:event, status: :published) }
  let(:ticket_type) { create(:ticket_type, event: event, price: 120.0, status: :published, hidden: false) }
  let(:gateway) { instance_double(Payments::RazorpayGateway, key_id: 'key', valid_signature?: true, valid_webhook_signature?: true) }
  let!(:leader) { pending_ticket('Leader') }
  let!(:member) { pending_ticket('Member') }

  before do
    allow(Payments::RazorpayGateway).to receive_messages(for_event: gateway, default: gateway)
    order_number = 0
    allow(gateway).to receive(:create_order) do |amount_subunits:, **|
      order_number += 1
      { 'id' => "order_#{order_number}", 'amount' => amount_subunits, 'created_at' => Time.current.to_i }
    end
    allow(gateway).to receive(:fetch_payment) { |id| { 'id' => id, 'method' => 'card' } }
  end

  def pending_ticket(name, **attributes)
    create(:ticket, event: event, ticket_type: ticket_type, attendee_name: name,
                    attendee_email: "#{name.parameterize}@example.com", registered_by_email: 'leader@example.com',
                    status: :pending_payment, payment_status: :pending, **attributes)
  end

  def create_order(ticket)
    post "/v1/public/events/#{event.slug}/payments/create_order", params: { ticket_public_id: ticket.public_id }
    JSON.parse(response.body)['data']
  end

  def pay(ticket, order_id, endpoint: 'verify')
    post "/v1/public/events/#{event.slug}/payments/#{endpoint}", params: {
      ticket_public_id: ticket.public_id, razorpay_order_id: order_id,
      razorpay_payment_id: "pay_#{order_id}", razorpay_signature: 'valid'
    }
  end

  def webhook(name, ticket, order_id)
    entity = { id: "pay_#{order_id}", order_id: order_id, method: 'fpx',
               notes: { ticket_public_id: ticket.public_id, registered_by_email: 'leader@example.com' } }
    post '/v1/public/payments/webhook', params: { event: name, payload: { payment: { entity: entity } } }.to_json,
                                        headers: { 'CONTENT_TYPE' => 'application/json' }
  end

  def paid_names
    event.tickets.where(payment_status: :paid, status: :purchased).pluck(:attendee_name)
  end

  %w[verify callback].each do |endpoint|
    it "#{endpoint} leaves a ticket added after the order unpaid" do
      order = create_order(leader)
      pending_ticket('Late')

      pay(leader, order['order_id'], endpoint: endpoint)

      expect(paid_names).to contain_exactly('Leader', 'Member')
    end

    it "#{endpoint} rejects an order that was made for another ticket" do
      other = pending_ticket('Other', registered_by_email: nil)
      order = create_order(other)

      pay(leader, order['order_id'], endpoint: endpoint)

      expect(paid_names).to be_empty
    end
  end

  it 'webhook leaves a ticket added after the order unpaid' do
    order = create_order(leader)
    pending_ticket('Late')

    webhook('payment.captured', leader, order['order_id'])

    expect(paid_names).to contain_exactly('Leader', 'Member')
  end

  it 'webhook marks nothing when the order was made for another ticket' do
    order = create_order(pending_ticket('Other', registered_by_email: nil))

    webhook('payment.captured', leader, order['order_id'])

    expect(response).to have_http_status(:ok)
    expect(paid_names).to be_empty
  end

  it 'reuses the order while the group is unchanged' do
    expect(create_order(leader)['order_id']).to eq(create_order(leader)['order_id'])
  end

  it 'charges the full amount again once the group has grown, and still honours the older order' do
    old_order = create_order(leader)
    pending_ticket('Late')
    new_order = create_order(leader)

    expect(new_order['amount']).to eq(36_000)

    pay(leader, old_order['order_id'])
    expect(paid_names).to contain_exactly('Leader', 'Member')

    webhook('payment.captured', leader, new_order['order_id'])
    expect(paid_names).to contain_exactly('Leader', 'Member', 'Late')
  end

  it 'marks the whole group when a failed attempt is retried on the same order' do
    order = create_order(leader)
    webhook('payment.failed', leader, order['order_id'])

    pay(leader, order['order_id'])

    expect(paid_names).to contain_exactly('Leader', 'Member')
  end

  it 'does not let a failed payment tie its order to another ticket' do
    order = create_order(pending_ticket('Other', registered_by_email: nil))

    webhook('payment.failed', leader, order['order_id'])
    expect(leader.reload.payment_status).to eq('pending')

    pay(leader, order['order_id'])
    expect(paid_names).to be_empty
  end

  it 'honours an older order after a failed attempt on it' do
    leader.create_ticket_payment!(gateway: 'razorpay', amount: 240, status: 'pending',
                                  gateway_response: { 'id' => 'order_old' })
    webhook('payment.failed', leader, 'order_old')

    pay(leader, 'order_old')

    expect(paid_names).to contain_exactly('Leader', 'Member')
  end

  it 'honours an order created before coverage was recorded, without later tickets' do
    leader.create_ticket_payment!(gateway: 'razorpay', amount: 240, status: 'pending',
                                  gateway_response: { 'id' => 'order_old' })
    pending_ticket('Late', created_at: 5.minutes.from_now)

    pay(leader, 'order_old')

    expect(paid_names).to contain_exactly('Leader', 'Member')
  end
end
