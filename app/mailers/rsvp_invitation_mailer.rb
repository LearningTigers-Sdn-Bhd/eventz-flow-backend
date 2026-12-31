class RsvpInvitationMailer < ApplicationMailer
  DEFAULT_MESSAGE = "You are invited to join us. Please let us know if you can make it.".freeze

  def invitation_email(invitation, reminder = false)
    @invitation = invitation
    @event = invitation.event
    @reminder = reminder
    setting = @event.rsvp_setting
    @message = setting&.email_message.presence || DEFAULT_MESSAGE
    @deadline = setting&.reply_deadline
    @accept_url = invitation.rsvp_url(answer: 'accept')
    @decline_url = invitation.rsvp_url(answer: 'decline')
    @contact_email = @event.event_email_setting&.contact_email.presence
    @venue = [@event.venue_name, @event.venue_address].compact_blank.join(', ')
    subject = setting&.email_subject.presence || "You are invited to #{@event.title}"

    mail(to: invitation.email, from: sender_from, subject: reminder ? "Reminder: #{subject}" : subject)
  end

  private

  def sender_from
    setting = @event.event_email_setting
    format_sender(setting&.sender_name.presence || @event.title, setting&.sender_address.presence || DEFAULT_SENDER_ADDRESS)
  end
end
