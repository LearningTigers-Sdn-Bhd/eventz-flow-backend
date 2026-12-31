require 'swagger_helper'

RSpec.describe 'V1::RsvpInvitations', type: :request do
  include ActiveJob::TestHelper

  let(:org_owner) { create(:user, :org_owner) }
  let(:event) { create(:event, status: :published, use_rsvp: true) }
  let(:event_admin) { create(:user, :member).tap { |u| create(:event_assignment, role: :event_admin, event: event, user: u) } }
  let(:base) { "/v1/events/#{event.id}/rsvp_invitations" }

  def headers_for(user) = { 'Authorization' => "Bearer #{JwtService.generate_tokens(user)[:access_token]}" }
  def json = JSON.parse(response.body)

  it 'needs a login and the feature switch' do
    get base
    expect(response).to have_http_status(:unauthorized)

    event.update!(use_rsvp: false)
    get base, headers: headers_for(org_owner)
    expect(response).to have_http_status(:forbidden)
  end

  it 'stores, edits, finds and exports the custom fields the event asks for, and no others' do
    event.update!(labels_data: { 'agency' => 'Agency' })
    form = create(:registration_form, event: event, custom_labels_data: [{ 'key' => 'jawatan', 'label' => 'Jawatan' }])
    create(:registration_form_ticket_type, registration_form: form, ticket_type: create(:ticket_type, event: event, name: 'Speaker'),
                                           custom_labels_data: [{ 'key' => 'topic', 'label' => 'Topic' }])
    row = { email: 'a@example.com', custom_fields_data: { agency: ' JKR ', jawatan: 'Pengarah', topic: '', made_up: 'x' } }
    post base, params: { invitations: [row] }, headers: headers_for(org_owner), as: :json
    invitation = event.rsvp_invitations.sole
    expect(invitation.custom_fields_data).to eq('agency' => 'JKR', 'jawatan' => 'Pengarah')

    get base, params: { q: 'pengar' }, headers: headers_for(org_owner)
    expect(json['data'].size).to eq(1)
    expect(json['custom_fields'].pluck('key', 'label', 'only_for')).to eq([%w[agency Agency] << nil, %w[jawatan Jawatan] << nil, %w[topic Topic Speaker]])

    invitation.update!(custom_fields_data: invitation.custom_fields_data.merge('old_field' => 'kept'))
    patch "#{base}/#{invitation.id}", params: { custom_fields_data: { agency: '', jawatan: 'Ketua' } }, headers: headers_for(org_owner), as: :json
    expect(json['custom_fields_data']).to eq('jawatan' => 'Ketua', 'old_field' => 'kept')

    get "#{base}/export", headers: headers_for(org_owner)
    sheet = Roo::Excelx.new(StringIO.new(response.body)).sheet('All')
    expect(sheet.to_a.flatten).to include('Agency', 'Jawatan', 'Topic', 'Ketua')

  end

  it 'tells the panel menu whether the feature is on' do
    get "/v1/events/#{event.id}/sidebar_context", headers: headers_for(org_owner)
    expect(json['currentEvent']).to include('use_rsvp' => true)
  end

  it 'lists one group with counts for all of them' do
    declined = create(:rsvp_invitation, event: event, status: :declined, decline_reason: 'Busy', responded_at: Time.current)
    create(:rsvp_invitation, event: event, status: :accepted)
    create(:rsvp_invitation, event: event)
    create(:rsvp_invitation)

    get base, params: { group: 'declined' }, headers: headers_for(event_admin)
    expect(json['data'].pluck('id', 'decline_reason', 'ticket')).to eq([[declined.id, 'Busy', nil]])
    expect(json['summary']).to eq('no_reply' => 1, 'accepted' => 1, 'registered' => 0, 'declined' => 1, 'total' => 3)

    get base, params: { q: declined.email.upcase }, headers: headers_for(event_admin)
    expect(json['data'].size).to eq(1)
  end

  it 'gives personal links only to those who manage the list' do
    invitation = create(:rsvp_invitation, event: event)
    get base, headers: headers_for(org_owner)
    expect(json['data'].first['link']).to eq(invitation.rsvp_url)
    get base, headers: headers_for(event_admin)
    expect(json['data'].first).not_to have_key('link')
  end

  it 'lets org owners add, edit, send and delete, but not event admins' do
    rows = { invitations: [{ email: 'a@example.com', name: 'A' }, { email: 'bad' }] }
    post base, params: rows, headers: headers_for(event_admin), as: :json
    expect(response).to have_http_status(:forbidden)

    post base, params: rows, headers: headers_for(org_owner), as: :json
    expect(response).to have_http_status(:created)
    expect(json).to include('created' => 1, 'skipped' => 0)
    id = json['ids'].first

    patch "#{base}/#{id}", params: { phone: '+60111111111' }, headers: headers_for(org_owner), as: :json
    expect(json['phone']).to eq('+60111111111')

    patch "#{base}/#{id}", params: { phone: 'not a phone' }, headers: headers_for(org_owner), as: :json
    expect(response).to have_http_status(:unprocessable_content)

    post "#{base}/deliver", params: { channels: %w[email], ids: [id] }, headers: headers_for(org_owner), as: :json
    expect(response).to have_http_status(:accepted)
    expect(SendRsvpInvitationsJob).to have_been_enqueued.with(event.id, [id], %w[email], false)

    post "#{base}/deliver", params: { channels: %w[whatsapp] }, headers: headers_for(org_owner), as: :json
    expect(json['error']).to include('WhatsApp webhook address')

    delete "#{base}/#{id}", headers: headers_for(org_owner)
    expect(response).to have_http_status(:no_content)
  end

  it 'only reaches new people, plus the groups chosen for a reminder' do
    invited = create(:rsvp_invitation, event: event)
    accepted = create(:rsvp_invitation, event: event, status: :accepted)
    declined = create(:rsvp_invitation, event: event, status: :declined)
    [invited, accepted, declined].each { |invitation| create(:email_delivery, related: invitation, recipient: invitation.email, status: 'sent') }
    failed = create(:rsvp_invitation, event: event, email_sent_at: 1.hour.ago)
    create(:email_delivery, related: failed, recipient: failed.email, status: 'failed')
    fresh = create(:rsvp_invitation, event: event)
    send_to = ->(**extra) { post "#{base}/deliver", params: { channels: %w[email], **extra }, headers: headers_for(org_owner), as: :json }

    send_to.call(preview: true)
    expect(response).to have_http_status(:ok)
    expect(json).to eq('invitations' => 2, 'reminders' => { 'no_reply' => 1, 'accepted' => 1 })
    expect(SendRsvpInvitationsJob).not_to have_been_enqueued

    send_to.call
    expect(SendRsvpInvitationsJob).to have_been_enqueued.with(event.id, contain_exactly(failed.id, fresh.id), %w[email], false)

    send_to.call(remind: %w[accepted declined])
    expect(SendRsvpInvitationsJob).to have_been_enqueued.with(event.id, contain_exactly(failed.id, fresh.id, accepted.id), %w[email], true)

    # Someone who declined can only be messaged by selecting them.
    send_to.call(ids: [declined.id], remind: %w[declined])
    expect(SendRsvpInvitationsJob).to have_been_enqueued.with(event.id, [declined.id], %w[email], true)

    send_to.call(ids: [], remind: %w[no_reply])
    expect(json['email']).to eq(0)
  end

  describe 'when a send is refused' do
    let!(:invitation) { create(:rsvp_invitation, event: event) }

    def refusal(**extra)
      post "#{base}/deliver", params: { channels: %w[email], **extra }, headers: headers_for(org_owner), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(SendRsvpInvitationsJob).not_to have_been_enqueued
      json['error']
    end

    it 'says why' do
      expect(refusal(channels: [])).to eq('Choose email or WhatsApp')
      expect(refusal(channels: %w[fax])).to eq('Choose email or WhatsApp')

      EventEmailSetting.create!(event: event, disabled_categories: ['rsvp_invitation'])
      expect(refusal).to include('turned off')
      EventEmailSetting.delete_all

      event.update!(status: :draft)
      expect(refusal).to include('Publish the event')
      event.update!(status: :published)

      create(:rsvp_setting, event: event, reply_deadline: 1.minute.ago)
      expect(refusal).to eq('Replies are closed for this event')
    end
  end

  it 'says so when the only people to remind were messaged a moment ago' do
    invitation = create(:rsvp_invitation, event: event, email_sent_at: 1.minute.ago)
    remind = -> { post "#{base}/deliver", params: { channels: %w[email], remind: %w[no_reply] }, headers: headers_for(org_owner), as: :json }
    remind.call
    expect(json['error']).to include('less than 5 minutes ago')
    expect(SendRsvpInvitationsJob).not_to have_been_enqueued

    invitation.update_columns(email_sent_at: 6.minutes.ago)
    remind.call
    expect(json['email']).to eq(1)
  end

  it 'counts people without a phone when sending by WhatsApp too' do
    create(:rsvp_setting, event: event)
    create(:rsvp_invitation, event: event)
    create(:rsvp_invitation, event: event, phone: nil)
    post "#{base}/deliver", params: { channels: %w[email whatsapp] }, headers: headers_for(org_owner), as: :json
    expect(json).to eq('email' => 2, 'whatsapp' => 1, 'without_phone' => 1)
    post "#{base}/deliver", params: { channels: %w[whatsapp] }, headers: headers_for(org_owner), as: :json
    expect(json['email']).to eq(0)
  end

  it 'limits how many people are added at once, and pages the list' do
    post base, params: { invitations: [] }, headers: headers_for(org_owner), as: :json
    expect(response).to have_http_status(:unprocessable_content)
    stub_const('Rsvp::Importer::MAX_ROWS', 2)
    rows = Array.new(3) { |n| { email: "p#{n}@example.com" } }
    post base, params: { invitations: rows }, headers: headers_for(org_owner), as: :json
    expect(json['error']).to eq('Add between 1 and 2 people at a time')

    create_list(:rsvp_invitation, 3, event: event)
    get base, params: { per_page: 2, page: 2 }, headers: headers_for(org_owner)
    expect(json['data'].size).to eq(1)
    expect(json['summary']['total']).to eq(3)
  end

  it 'never touches an invitation through another event' do
    other = create(:rsvp_invitation)
    patch "#{base}/#{other.id}", params: { name: 'X' }, headers: headers_for(org_owner), as: :json
    expect(response).to have_http_status(:not_found)
    delete "#{base}/#{other.id}", headers: headers_for(org_owner)
    expect(response).to have_http_status(:not_found)
  end

  it 'notes every kind of ticket in the export, and writes formulas as text' do
    type = create(:ticket_type, event: event, price: 0, quantity: 50)
    ticket = lambda do |n, status|
      create(:ticket, event: event, ticket_type: type, attendee_email: "t#{n}@example.com", attendee_name: "T #{n}", status: status, payment_status: :paid)
    end
    create(:rsvp_invitation, event: event, name: '=1+1', email: 'a@example.com')
    create(:rsvp_invitation, event: event, name: 'Has', status: :accepted, ticket: ticket.call(1, :purchased))
    create(:rsvp_invitation, event: event, name: 'Gone', status: :declined, ticket: ticket.call(2, :canceled))
    create(:rsvp_invitation, event: event, name: 'Paid', status: :declined, ticket: ticket.call(3, :purchased))

    get "#{base}/export", headers: headers_for(org_owner)
    sheet = Roo::Excelx.new(StringIO.new(response.body)).sheet('All')
    expect(sheet.to_a.to_h { |row| [row.first, row.last] })
      .to include('=1+1' => 'Not registered', 'Has' => 'Has ticket', 'Gone' => 'Cancelled', 'Paid' => 'Ticket still valid')
    expect((1..sheet.last_row).none? { |row| sheet.formula(row, 1) }).to be(true)
  end

  it 'never sends to an invitation of another event' do
    other = create(:rsvp_invitation)
    post "#{base}/deliver", params: { channels: %w[email], ids: [other.id] }, headers: headers_for(org_owner), as: :json
    expect(json['email']).to eq(0)
    expect(SendRsvpInvitationsJob).not_to have_been_enqueued
  end

  it 'exports Excel, whole or declined only' do
    create(:rsvp_invitation, event: event, status: :declined, name: 'Declined Dana')
    get "#{base}/export", headers: headers_for(event_admin)
    book = Roo::Excelx.new(StringIO.new(response.body))
    expect(book.sheets).to eq(['All', 'No reply', 'Accepted, not registered', 'Registered', 'Declined'])

    get "#{base}/export", params: { group: 'declined' }, headers: headers_for(event_admin)
    book = Roo::Excelx.new(StringIO.new(response.body))
    expect(book.sheets).to eq(['Declined'])
    expect(book.sheet(0).row(5).first).to eq('Declined Dana')
  end

  describe 'settings' do
    let(:path) { "/v1/events/#{event.id}/rsvp_setting" }

    it 'saves texts and shows the secret only when it is generated' do
      put path, params: { registration_url: 'https://summit.example.com/register', email_subject: 'Hi' }, headers: headers_for(org_owner), as: :json
      expect(json).to include('registration_url' => 'https://summit.example.com/register')
      expect(json).not_to have_key('webhook_secret')

      post "#{path}/secret", headers: headers_for(org_owner)
      secret = json['webhook_secret']
      expect(secret).to start_with(json['secret_prefix'])
      expect(event.reload.rsvp_setting).to have_attributes(webhook_secret: secret, email_subject: 'Hi')

      put path, params: { registration_url: 'javascript:alert(1)' }, headers: headers_for(org_owner), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      get path, headers: headers_for(event_admin)
      expect(response).to have_http_status(:forbidden)
    end

    it 'needs the feature switch' do
      event.update!(use_rsvp: false)
      get path, headers: headers_for(org_owner)
      expect(response).to have_http_status(:forbidden)
    end

    it 'has defaults before anything is saved' do
      get path, headers: headers_for(org_owner)
      expect(json).to include('secret_prefix' => nil, 'registration_url' => nil, 'default_registration_url' => event.public_registration_url)
      expect(RsvpSetting.count).to eq(0)
    end

    it 'sends invitees to the event website when it has its own reply page, else to EventzFlow' do
      invitation = create(:rsvp_invitation, event: event)
      default = invitation.rsvp_url(answer: 'accept')
      expect(default).to eq("#{RsvpInvitation.frontend_url}/rsvp/#{invitation.token}?answer=accept")

      put path, params: { rsvp_page_url: ' https://summit.example.com/rsvp/ ' }, headers: headers_for(org_owner), as: :json
      expect(json['rsvp_page_url']).to eq('https://summit.example.com/rsvp')
      moved = RsvpInvitation.find(invitation.id)
      expect(moved.rsvp_url(answer: 'accept')).to eq("https://summit.example.com/rsvp/#{invitation.token}?answer=accept")

      put path, params: { rsvp_page_url: 'https://summit.example.com/?page=rsvp' }, headers: headers_for(org_owner), as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(json['errors']).to eq(['Reply page must not contain ? or #'])

      put path, params: { rsvp_page_url: '' }, headers: headers_for(org_owner), as: :json
      expect(RsvpInvitation.find(invitation.id).rsvp_url(answer: 'accept')).to eq(default)
    end
  end

  path '/v1/events/{event_id}/rsvp_invitations' do
    get 'List RSVP invitations' do
      tags 'RSVP'
      produces 'application/json'
      security [bearerAuth: []]
      parameter name: :event_id, in: :path, type: :string
      parameter name: :group, in: :query, required: false,
                schema: { type: :string, enum: %w[no_reply accepted registered declined] }
      parameter name: :q, in: :query, type: :string, required: false

      response '200', 'invitations with counts per group' do
        let(:event_id) { event.id }
        let(:Authorization) { headers_for(org_owner)['Authorization'] }
        run_test!
      end
    end
  end
end
