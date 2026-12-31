require 'rails_helper'

RSpec.describe RsvpInvitation do
  include ActiveJob::TestHelper

  let(:event) { create(:event, status: :published, use_rsvp: true) }
  let(:type) { create(:ticket_type, event: event, price: 0, quantity: 50) }
  let(:invitation) { create(:rsvp_invitation, event: event, email: 'aina@example.com') }

  def ticket_for(email, **attrs)
    create(:ticket, event: event, ticket_type: type, attendee_email: email, attendee_name: "Guest #{Ticket.count}",
                    status: :purchased, payment_status: :paid, **attrs)
  end

  it 'cleans contact details and rejects bad or repeated ones' do
    invitation
    expect(build(:rsvp_invitation, event: event, email: ' AINA@Example.com ')).not_to be_valid
    expect(build(:rsvp_invitation, event: event, email: 'nope')).not_to be_valid
    expect(build(:rsvp_invitation, event: event, phone: 'call me')).not_to be_valid
    expect(build(:rsvp_invitation, event: event, name: 'a' * 256)).not_to be_valid
    expect(build(:rsvp_invitation, event: event, name: ' ', phone: '')).to have_attributes(valid?: true, name: nil, phone: nil)
    expect(build(:rsvp_invitation, email: 'aina@example.com')).to be_valid
  end

  it 'only accepts its own kind of signed link' do
    expect(described_class.find_by_token(invitation.token)).to eq(invitation)
    expect(described_class.find_by_token(invitation.signed_id(purpose: :other))).to be_nil
    expect(described_class.find_by_token("#{invitation.token}x")).to be_nil
    expect(described_class.find_by_token(nil)).to be_nil

    sent = invitation.token
    invitation.update!(name: 'Aina Rahman')
    expect(described_class.find_by_token(sent)).to eq(invitation)
    invitation.update!(email: 'corrected@example.com')
    expect(described_class.find_by_token(sent)).to be_nil
    expect(described_class.find_by_token(invitation.token)).to eq(invitation)
  end

  it 'stops only the WhatsApp link when the phone number is corrected' do
    invitation.update!(phone: '+60111111111')
    invitation.update!(whatsapp_sent_at: 1.day.ago, whatsapp_status: 'sent')
    emailed = invitation.token
    messaged = invitation.token(via: 'whatsapp')
    button = invitation.public_id
    expect(described_class.find_by_token(messaged)).to eq(invitation)
    invitation.update!(name: 'Aina Rahman', email: 'moved@example.com')
    expect(described_class.find_by_token(messaged)).to eq(invitation)
    expect(described_class.find_by_token(emailed)).to be_nil

    emailed = invitation.token
    invitation.update!(phone: '+60122222222')
    expect(described_class.find_by_token(messaged)).to be_nil
    expect(described_class.find_by_token(emailed)).to eq(invitation)
    expect(invitation.reload).to have_attributes(contacted?: false, whatsapp_sent_at: nil, whatsapp_status: nil)
    expect(invitation.public_id).not_to eq(button)
  end

  it 'searches text literally' do
    invitation.update!(name: '100% Aina')
    create(:rsvp_invitation, event: event, name: '100 Bakar')
    expect(event.rsvp_invitations.search('100%')).to eq([invitation])
    expect(event.rsvp_invitations.search("'; --")).to be_empty
  end

  it 'treats a corrected address as someone not invited yet' do
    create(:email_delivery, related: invitation, recipient: invitation.email, status: 'delivered')
    invitation.update!(email_sent_at: Time.current)
    expect(described_class.find(invitation.id)).to be_contacted

    invitation.update!(email: 'aina.new@example.com')
    expect(described_class.find(invitation.id)).to have_attributes(contacted?: false, email_status: nil, email_sent_at: nil)
  end

  it 'does not count an email that was skipped because the organizer turned it off' do
    invitation.update!(email_sent_at: Time.current)
    create(:email_delivery, related: invitation, recipient: nil, status: 'skipped')
    expect(described_class.find(invitation.id)).to have_attributes(contacted?: false, email_status: 'skipped')
  end

  describe 'where Accept leads' do
    it 'uses the first open form, the event page without one, and the event website when it has one' do
      event.update!(public_registration_url: nil)
      expect(invitation.registration_url).to eq("#{described_class.frontend_url}/events/#{event.slug}?#{{ rsvp: invitation.token }.to_query}")

      create(:registration_form, event: event, slug: 'vip', position: 1)
      expect(invitation.registration_url).to include("/events/#{event.slug}/register/vip?rsvp=")

      event.update!(public_registration_url: 'https://summit.example.com/')
      expect(invitation.registration_url).to start_with('https://summit.example.com/register/vip?rsvp=')
    end

    it 'keeps what is already in the address' do
      create(:rsvp_setting, event: event, registration_url: 'https://summit.example.com/join?ref=a%20b#form')
      expect(invitation.registration_url).to eq("https://summit.example.com/join?ref=a%20b&#{{ rsvp: invitation.token }.to_query}#form")
    end

    it 'survives an address that cannot be parsed' do
      event.update_columns(public_registration_url: 'https://my summit.example.com')
      expect { invitation.registration_url }.not_to raise_error
    end
  end

  describe 'linking tickets' do
    it 'gives a forwarded link to the person who registered, not to its owner' do
      other = create(:rsvp_invitation, event: event, email: 'bakar@example.com')
      ticket = ticket_for('bakar@example.com')
      described_class.link_ticket(ticket, token: invitation.token)
      expect(other.reload.group).to eq('registered')
      expect(invitation.reload.group).to eq('no_reply')
    end

    it 'counts registering again as a yes, even with an older ticket still valid' do
      old = ticket_for('someone@example.com')
      invitation.update!(ticket: old, status: :declined, decline_reason: 'Busy')
      ticket_for('aina@example.com')
      expect(invitation.reload).to have_attributes(group: 'registered', decline_reason: nil)
    end

    it 'keeps when someone accepted, once they also register' do
      accepted_at = 1.day.ago.round
      invitation.update!(status: :accepted, responded_via: 'email', responded_at: accepted_at)
      ticket = ticket_for('aina@example.com')
      expect(invitation.reload).to have_attributes(ticket: ticket, responded_via: 'email', responded_at: accepted_at)
      expect(invitation.responses).to be_empty
    end

    it 'keeps the first ticket when more are bought with the same email' do
      event.update!(allow_multiple_tickets_per_email: true)
      invitation
      first = ticket_for('aina@example.com')
      ticket_for('aina@example.com')
      expect(invitation.reload.ticket).to eq(first)
      expect(invitation.responses.count).to eq(1)
    end

    it 'does nothing when the switch is off, and never breaks a registration' do
      invitation
      event.update!(use_rsvp: false)
      expect(ticket_for('aina@example.com')).to be_persisted
      expect(invitation.reload.group).to eq('no_reply')

      event.update!(use_rsvp: true)
      allow_any_instance_of(described_class).to receive(:register!).and_raise('boom')
      expect(Rails.logger).to receive(:error).with(/could not link ticket/)
      Ticket.delete_all
      expect(ticket_for('aina@example.com')).to be_persisted
    end

    it 'un-registers someone whose ticket is refunded or archived' do
      invitation
      ticket = ticket_for('aina@example.com')
      expect(event.rsvp_invitations.in_group('registered')).to eq([invitation])

      ticket.update_columns(status: Ticket.statuses[:refunded])
      expect(event.rsvp_invitations.in_group('accepted')).to eq([invitation])
      expect(invitation.reload.group).to eq('accepted')

      ticket.update_columns(status: Ticket.statuses[:purchased])
      ticket.destroy!
      expect(event.rsvp_invitations.in_group('accepted')).to eq([invitation])
      expect(described_class.find(invitation.id).group).to eq('accepted')
    end
  end

  it 'follows a renamed custom field' do
    event.update!(labels_data: { 'agency' => 'Agency' })
    invitation.update!(custom_fields_data: { 'agency' => 'JKR' })
    event.reload.update!(labels_data: { 'ministry' => 'Agency' })
    expect(invitation.reload.custom_fields_data).to eq('ministry' => 'JKR')
  end

  it 'takes its answers with it when deleted' do
    invitation.responses.create!(answer: 'accept', via: 'email', replied_at: Time.current)
    expect { invitation.reload.destroy! }.to change(RsvpResponse, :count).by(-1)
  end
end
