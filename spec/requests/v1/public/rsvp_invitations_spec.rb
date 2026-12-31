require 'rails_helper'

RSpec.describe 'Public RSVP', type: :request do
  include ActiveJob::TestHelper

  let(:event) { create(:event, status: :published, use_rsvp: true) }
  let(:invitation) { create(:rsvp_invitation, event: event) }
  let(:link) { "/v1/public/rsvp_invitations/#{invitation.token}" }

  def json = JSON.parse(response.body)

  describe 'personal link' do
    it 'shows the invitation without recording anything' do
      invitation.update!(custom_fields_data: { 'jawatan' => 'Pengarah' })
      get link
      expect(json['data']['custom_fields_data']).to eq('jawatan' => 'Pengarah')
      expect(response).to have_http_status(:ok)
      expect(json['data']).to include('email' => invitation.email, 'status' => 'no_reply', 'closed' => false)
      expect(invitation.reload).to be_no_reply
    end

    it 'records an answer and hands over the registration link' do
      post "#{link}/respond", params: { answer: 'accept', via: 'whatsapp' }, as: :json
      expect(json['data']['status']).to eq('accepted')
      expect(json['data']['registration_url']).to start_with('https://forms.example.com').and include('rsvp=')
      expect(invitation.reload.responded_via).to eq('whatsapp')
    end

    it 'declines, changes to yes, and says when replies are closed' do
      post "#{link}/respond", params: { answer: 'decline', reason: 'Travelling' }, as: :json
      expect(json['data']).to include('status' => 'declined', 'ticket_public_id' => nil)
      post "#{link}/respond", params: { answer: 'accept' }, as: :json
      expect(json['data']['status']).to eq('accepted')
      expect(invitation.reload).to have_attributes(decline_reason: nil, responded_via: 'email')
      expect(invitation.responses.pluck(:answer)).to eq(%w[decline accept])

      post "#{link}/respond", params: { answer: 'maybe' }, as: :json
      expect(response).to have_http_status(:unprocessable_content)

      deadline = 1.minute.ago
      create(:rsvp_setting, event: event, reply_deadline: deadline)
      get link
      expect(json['data']).to include('closed' => true)
      expect(Time.zone.parse(json['data']['reply_deadline'])).to be_within(1.second).of(deadline)
      post "#{link}/respond", params: { answer: 'decline' }, as: :json
      expect(json['message']).to eq('Replies are closed for this event')
    end

    it 'shows the ticket instead of the registration link once registered' do
      ticket = create(:ticket, event: event, ticket_type: create(:ticket_type, event: event, price: 0), attendee_email: invitation.email,
                               status: :purchased, payment_status: :paid)
      get link
      expect(json['data']).to include('status' => 'registered', 'registration_url' => nil, 'ticket_public_id' => ticket.public_id)
    end

    it 'is 404 for a made-up link, a deleted invitation, or when the switch is off' do
      get '/v1/public/rsvp_invitations/nope'
      expect(response).to have_http_status(:not_found)
      event.update!(use_rsvp: false)
      get link
      expect(response).to have_http_status(:not_found)
      event.update!(use_rsvp: true)
      url = link
      invitation.destroy!
      get url
      expect(response).to have_http_status(:not_found)
    end
  end

  describe 'registering' do
    let!(:type) { create(:ticket_type, event: event, price: 0) }

    def register(email, **extra)
      post "/v1/public/events/#{event.slug}/register", as: :json,
           params: { ticket_type_id: type.id, attendee_name: 'Aina Guest', attendee_email: email, attendee_phone: '+60123456789', **extra }
      expect(response).to have_http_status(:created)
    end

    it 'links the ticket by the personal link, even with another email' do
      register('work@example.com', rsvp_token: invitation.token)
      expect(invitation.reload).to have_attributes(group: 'registered', ticket: Ticket.last)
    end

    it 'links by email without the link' do
      invitation.declined!
      register(invitation.email)
      expect(invitation.reload.group).to eq('registered')
    end

    it 'ignores a link from another event' do
      other = create(:rsvp_invitation)
      register('work@example.com', rsvp_token: other.token)
      expect(other.reload).to be_no_reply
    end
  end

  describe 'the whole email journey' do
    let(:owner) { { 'Authorization' => "Bearer #{JwtService.generate_tokens(create(:user, :org_owner))[:access_token]}" } }
    let(:base) { "/v1/events/#{event.id}/rsvp_invitations" }
    let(:mails) { ActionMailer::Base.deliveries }

    before do
      create(:ticket_type, event: event, price: 0)
      # The gate between two sends lives in Redis.
      allow(EmailDelivery::AuditedDelivery).to receive(:wait_for_send_slot)
      mails.clear
    end

    def send_invitations(**extra)
      perform_enqueued_jobs { post "#{base}/deliver", params: { channels: %w[email], **extra }, headers: owner, as: :json }
      expect(response).to have_http_status(:accepted)
    end

    def list = get(base, headers: owner).then { json['data'].to_h { |row| [row['email'], row.slice('group', 'email_status').values] } }

    def token_in(mail, answer) = mail.text_part.decoded[%r{/rsvp/(\S+)\?answer=#{answer}}, 1]

    it 'invites, takes answers from the emailed links, registers, and never writes to anyone twice' do
      rows = %w[yes no quiet].map { |who| { email: "#{who}@example.com", name: who.capitalize } }
      post base, params: { invitations: rows }, headers: owner, as: :json
      send_invitations
      expect(mails.map(&:to).flatten).to match_array(rows.pluck(:email))
      expect(list.values).to all(eq(%w[no_reply sent]))

      yes, no = %w[yes no].map { |who| mails.find { |mail| mail.to == ["#{who}@example.com"] } }
      post "/v1/public/rsvp_invitations/#{token_in(no, 'decline')}/respond", params: { answer: 'decline', reason: 'Busy' }, as: :json
      post "/v1/public/rsvp_invitations/#{token_in(yes, 'accept')}/respond", params: { answer: 'accept' }, as: :json
      token = Rack::Utils.parse_query(URI(json['data']['registration_url']).query)['rsvp']
      expect(list).to eq('yes@example.com' => %w[accepted sent], 'no@example.com' => %w[declined sent], 'quiet@example.com' => %w[no_reply sent])

      post "/v1/public/events/#{event.slug}/register", as: :json,
           params: { ticket_type_id: TicketType.last.id, attendee_name: 'Yes', attendee_email: 'yes@example.com', attendee_phone: '+60123456789', rsvp_token: token }
      expect(list['yes@example.com'].first).to eq('registered')

      mails.clear
      post base, params: { invitations: [{ email: 'late@example.com' }] }, headers: owner, as: :json
      send_invitations
      expect(mails.map(&:to)).to eq([['late@example.com']])

      mails.clear
      travel_to(10.minutes.from_now) { send_invitations(remind: %w[no_reply]) }
      expect(mails.map { |mail| [mail.to.first, mail.subject.start_with?('Reminder: ')] })
        .to contain_exactly(['quiet@example.com', true], ['late@example.com', true])
    end

    it 'invites again after a bounce, at the corrected address' do
      post base, params: { invitations: [{ email: 'tpyo@example.com' }] }, headers: owner, as: :json
      id = json['ids'].first
      send_invitations
      EmailDelivery.sole.update!(provider_message_id: 'email_1')

      allow(Resend::Webhooks).to receive(:verify).and_return(true)
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with('RESEND_WEBHOOK_SECRET', '').and_return('whsec_test')
      post '/v1/public/resend/webhook', params: { type: 'email.bounced', data: { email_id: 'email_1' } }.to_json,
                                        headers: { 'CONTENT_TYPE' => 'application/json', 'svix-id' => 'm', 'svix-timestamp' => '1', 'svix-signature' => 'v1,x' }
      expect(list).to eq('tpyo@example.com' => %w[no_reply bounced])

      patch "#{base}/#{id}", params: { email: 'typo@example.com' }, headers: owner, as: :json
      expect(json['email_status']).to be_nil
      mails.clear
      send_invitations
      expect(mails.sole.to).to eq(['typo@example.com'])
      expect(mails.sole.subject).not_to start_with('Reminder')
    end
  end

  describe 'WhatsApp reply webhook' do
    let!(:setting) { create(:rsvp_setting, event: event) }

    def reply(body, secret: setting.webhook_secret, timestamp: Time.current.to_i)
      raw = body.to_json
      post "/v1/public/events/#{event.id}/rsvp_webhook", params: raw, headers: {
        'Content-Type' => 'application/json', 'X-EventzFlow-Timestamp' => timestamp.to_s,
        'X-EventzFlow-Signature' => Rsvp::WebhookSignature.sign(secret, timestamp, raw)
      }
    end

    it 'records a signed reply once' do
      body = { invitation_id: invitation.public_id, answer: 'decline', reply_id: 'r1', reason: 'Sick' }
      2.times { reply(body) }
      expect(response).to have_http_status(:ok)
      expect(json['data']['outcome']).to eq('duplicate')
      expect(invitation.reload).to have_attributes(status: 'declined', decline_reason: 'Sick', responded_via: 'whatsapp')
      expect(invitation.responses.count).to eq(1)
    end

    it 'returns the registration link on accept' do
      reply({ invitation_id: invitation.public_id, answer: 'accept' })
      token = Rack::Utils.parse_query(URI(json['data']['registration_url']).query)['rsvp']
      expect(token).to eq(invitation.reload.token(via: 'whatsapp'))
    end

    it 'refuses buttons and links sent to a phone number that was corrected' do
      button = invitation.public_id
      link = "/v1/public/rsvp_invitations/#{invitation.token(via: 'whatsapp')}"
      get link
      expect(json['data']['registration_url']).to include({ rsvp: invitation.token(via: 'whatsapp') }.to_query)
      invitation.update!(phone: '+60199999999')

      reply({ invitation_id: button, answer: 'decline' })
      expect(response).to have_http_status(:not_found)
      post "#{link}/respond", params: { answer: 'decline' }, as: :json
      expect(response).to have_http_status(:not_found)
      expect(invitation.reload).to be_no_reply
    end

    it 'rejects wrong, old and missing signatures, and bad bodies' do
      body = { invitation_id: invitation.public_id, answer: 'decline' }
      reply(body, secret: 'wrong')
      expect(response).to have_http_status(:unprocessable_content)
      reply(body, timestamp: 10.minutes.ago.to_i)
      expect(response).to have_http_status(:unprocessable_content)
      post "/v1/public/events/#{event.id}/rsvp_webhook", params: body, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      reply(body.merge(replied_at: 'yesterday'))
      expect(response).to have_http_status(:unprocessable_content)
      reply(body.merge(invitation_id: create(:rsvp_invitation).public_id))
      expect(response).to have_http_status(:not_found)
      expect(invitation.reload).to be_no_reply
    end
  end

  it 'does not check in or reprint a cancelled ticket, whichever way it is scanned' do
    ticket = create(:ticket, :paid, event: event, ticket_type: create(:ticket_type, event: event), status: :canceled)
    admin = create(:user, :member).tap { |user| create(:event_assignment, role: :event_admin, event: event, user: user) }
    staff = { 'Authorization' => "Bearer #{JwtService.generate_tokens(admin)[:access_token]}" }
    body = { method: 'scan', value: ticket.public_id }

    [-> { post "/v1/public/events/#{event.slug}/check_in", params: body, as: :json },
     -> { post "/v1/public/events/#{event.slug}/check_in/reprint", params: body, as: :json },
     -> { patch "/v1/scan/#{ticket.public_id}/check_in", headers: staff },
     -> { patch "/v1/tickets/#{ticket.public_id}/check_in", headers: staff },
     -> { post '/v1/tickets/self_check_in', params: { public_id: ticket.public_id }, as: :json }].each do |scan|
      scan.call
      expect([response.status, json['message'] || json['error']]).to eq([422, ScannableCheckIn::CANCELED_MESSAGE])
    end
    expect(ticket.reload).not_to be_checked_in
  end
end
