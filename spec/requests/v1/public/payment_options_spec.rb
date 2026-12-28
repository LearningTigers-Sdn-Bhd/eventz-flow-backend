require 'rails_helper'

RSpec.describe 'V1::Public payment options', type: :request do
  let(:event) { create(:event, status: :published) }
  let(:ticket_type) { create(:ticket_type, event: event, price: 120.0, status: :published, hidden: false) }
  let(:bank) { { 'bank_name' => 'Maybank', 'account_number' => '1234', 'account_name' => 'Acme' } }
  let(:options) { { 'online' => false, 'manual' => true, 'pay_later' => true, **bank } }
  let!(:form) do
    create(:registration_form, event: event, name: 'Visitor', slug: 'visitor', payment_options: options).tap do |form|
      form.ticket_types << ticket_type
    end
  end
  let(:base) { "/v1/public/events/#{event.slug}" }

  def pending_ticket(name, **attributes)
    create(:ticket, event: event, ticket_type: ticket_type, attendee_name: name, status: :pending_payment,
                    payment_status: :pending, **attributes)
  end

  def group_of_two
    batch = { attendee_email: nil, registration_batch_id: SecureRandom.uuid }
    [pending_ticket('Leader', **batch), pending_ticket('Member', **batch)]
  end

  def data
    JSON.parse(response.body)['data']
  end

  it 'offers online payment only by default, and hides bank details that are not in use' do
    form.update!(payment_options: bank)

    get "#{base}/registration_forms"

    expect(data.first['payment_options']).to eq('online' => true, 'manual' => false, 'pay_later' => false)
  end

  it 'gives the bank details when bank transfer is on' do
    get "#{base}/registration_forms"

    expect(data.first['payment_options']).to eq(options)
  end

  it 'refuses an online order when the form does not take online payment' do
    post "#{base}/payments/create_order", params: { ticket_public_id: pending_ticket('Jane').public_id }

    expect(response).to have_http_status(:unprocessable_content)
    expect(JSON.parse(response.body)['message']).to include('Online payment is not available')
  end

  it 'gives what a whole group owes without exposing the other ticket ids' do
    leader, member = group_of_two

    get "#{base}/tickets/#{leader.public_id}"

    expect(data['payment_due']).to include('people' => 2, 'proof_uploaded' => false)
    expect(data['payment_due']['amount'].to_f).to eq(240.0)
    expect(response.body).not_to include(member.public_id)
  end

  it 'leaves out group members still waiting for a place' do
    leader, member = group_of_two
    member.update!(waiting_list: true)

    get "#{base}/tickets/#{leader.public_id}"

    expect(data['payment_due']).to include('people' => 1)
  end

  it 'owes nothing on paid and waiting-list tickets' do
    paid = create(:ticket, event: event, ticket_type: ticket_type, status: :purchased, payment_status: :paid)

    [paid, pending_ticket('Waiting', waiting_list: true)].each do |ticket|
      get "#{base}/tickets/#{ticket.public_id}"
      expect(data['payment_due']).to be_nil
    end
  end

  it 'attaches one receipt to the whole group only when asked' do
    leader, member = group_of_two
    file = -> { fixture_file_upload('test_image.png', 'image/png') }

    post "#{base}/tickets/#{leader.public_id}/payment_proof", params: { payment_proof: file.call }
    expect(member.reload.ticket_payment).to be_nil

    post "#{base}/tickets/#{leader.public_id}/payment_proof", params: { payment_proof: file.call, whole_group: true }
    expect(member.reload.ticket_payment.payment_proof).to be_attached
  end

  it "never touches tickets that only share the registrant's email" do
    victim = pending_ticket('Victim', registered_by_email: 'victim@example.com')
    stranger = pending_ticket('Stranger', registered_by_email: 'victim@example.com')

    post "#{base}/tickets/#{stranger.public_id}/payment_proof",
         params: { payment_proof: fixture_file_upload('test_image.png', 'image/png'), whole_group: true }

    expect(response).to have_http_status(:ok)
    expect(victim.reload.ticket_payment).to be_nil
  end

  it 'asks again when the organizer turned the receipt down, and reopens it for a new one' do
    ticket = pending_ticket('Jane')
    file = -> { fixture_file_upload('test_image.png', 'image/png') }
    proof_uploaded = lambda do
      get "#{base}/tickets/#{ticket.public_id}"
      data['payment_due']['proof_uploaded']
    end

    post "#{base}/tickets/#{ticket.public_id}/payment_proof", params: { payment_proof: file.call }
    expect(proof_uploaded.call).to be true

    ticket.reload.update!(payment_status: :failed)
    expect(proof_uploaded.call).to be false

    post "#{base}/tickets/#{ticket.public_id}/payment_proof", params: { payment_proof: file.call }
    expect(ticket.reload).to be_pending
    expect(proof_uploaded.call).to be true
  end

  describe 'emails about an unpaid ticket' do
    let(:ticket) { pending_ticket('Jane', attendee_email: 'jane@example.com') }
    let(:pay_url) { "/events/#{event.slug}/register/visitor?step=pay&ticket=#{ticket.public_id}" }

    def mails
      [TicketMailer.payment_pending_email(ticket), TicketMailer.group_payment_pending_email([ticket]),
       EventReminderMailer.pending_payment_reminder(ticket, event),
       EventReminderMailer.group_pending_payment_reminder([ticket], event)]
    end

    it 'carry the bank details and a link to pay' do
      mails.each do |mail|
        expect(mail.text_part.decoded).to include('RM 120.00', 'Maybank', '1234', 'Acme', pay_url)
        expect(CGI.unescapeHTML(mail.html_part.decoded)).to include('RM 120.00', 'Maybank', '1234', 'Acme', pay_url)
      end
    end

    it 'send groups to the payment page for their total' do
      member = pending_ticket('Member', attendee_email: 'member@example.com',
                                        registration_batch_id: SecureRandom.uuid, registered_by_email: 'jane@example.com')

      text = TicketMailer.payment_pending_email(member).text_part.decoded
      expect(text).to include('Group total is on the payment page')
      expect(text).not_to include('RM 120.00')
    end

    it 'stay as they were for forms that only take payment during registration' do
      form.update!(payment_options: {})

      mails.each { |mail| expect(mail.text_part.decoded).not_to include('step=pay') }
    end
  end
end
