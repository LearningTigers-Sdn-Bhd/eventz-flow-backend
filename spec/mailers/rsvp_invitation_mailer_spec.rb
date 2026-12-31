require 'rails_helper'

RSpec.describe RsvpInvitationMailer do
  let(:event) { create(:event, title: 'Summit', status: :published, use_rsvp: true) }
  let(:invitation) { create(:rsvp_invitation, event: event, name: 'Aina') }

  it 'offers accept and decline links and escapes the organizer message' do
    create(:rsvp_setting, event: event, email_subject: 'Join us', email_message: "Hello <b>there</b>\nSecond line")
    mail = described_class.invitation_email(invitation, true)
    html = mail.html_part.decoded

    expect(mail.subject).to eq('Reminder: Join us')
    expect(mail.to).to eq([invitation.email])
    expect(html).to include('answer=accept', 'answer=decline', '&lt;b&gt;there&lt;/b&gt;')
    expect(mail.text_part.decoded).to include("Accept: #{invitation.rsvp_url(answer: 'accept')}")
  end

  it 'reads well with nothing filled in' do
    event.update_columns(venue_name: nil, venue_address: nil)
    invitation.update!(name: nil)
    mail = described_class.invitation_email(invitation)
    expect(mail.subject).to eq('You are invited to Summit')
    [mail.html_part, mail.text_part].each do |part|
      expect(part.decoded).to include('Dear guest', described_class::DEFAULT_MESSAGE)
      expect(part.decoded).not_to include('Please reply by', 'Questions?')
    end
  end

  it 'shows the deadline in Malaysian time, the venue, the contact and the sender the organizer set' do
    event.update!(venue_name: 'KKICC')
    create(:rsvp_setting, event: event, reply_deadline: Time.utc(2030, 1, 1, 16, 0), email_message: "Tom & Jerry's")
    EventEmailSetting.create!(event: event, sender_name: 'Secretariat', contact_email: 'help@example.com')
    mail = described_class.invitation_email(invitation)
    [mail.html_part, mail.text_part].each do |part|
      expect(part.decoded).to include('02 January 2030, 12:00 AM', 'KKICC', 'help@example.com')
    end
    expect(mail.text_part.decoded).to include("Tom & Jerry's")
    expect(mail[:from].decoded).to include('Secretariat')
  end

  it 'can be resent from the email log' do
    delivery = create(:email_delivery, mailer_name: 'RsvpInvitationMailer', mailer_action: 'invitation_email',
                                       related: invitation, metadata: { reminder: true })
    expect(EmailDelivery::ArgsRebuilder.call(delivery)).to eq([invitation, true])
  end
end
