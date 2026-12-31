class EmailDelivery::ArgsRebuilder
  def self.call(delivery)
    new(delivery).call
  end

  def initialize(delivery)
    @delivery = delivery
  end

  # Returns the mailer args array for a (re)send, or nil if this
  # mailer/action + related combination is not supported for resend.
  def call
    case [@delivery.mailer_name, @delivery.mailer_action]
    when ['TicketMailer', 'confirmation_email'], ['TicketMailer', 'payment_pending_email'],
         ['TicketMailer', 'group_confirmation_email'], ['TicketMailer', 'voucher_showcase_email'],
         ['TicketMailer', 'business_matching_email']
      [@delivery.related].compact if @delivery.related.is_a?(Ticket)
    when ['ThankYouMailer', 'thank_you_email'], ['ThankYouMailer', 'feedback_reminder_email']
      [@delivery.related] if @delivery.related.is_a?(Ticket)
    when ['ThankYouMailer', 'exhibitor_thank_you_email'], ['ThankYouMailer', 'exhibitor_feedback_reminder_email']
      [@delivery.related] if @delivery.related.is_a?(EventVendor)
    when ['ExhibitorRegistrationMailer', 'registration_received_email'],
         ['ExhibitorRegistrationMailer', 'payment_confirmed_email']
      [@delivery.related].compact if @delivery.related.is_a?(ExhibitorKit)
    when ['TicketApplicationMailer', 'acknowledgement'],
         ['TicketApplicationMailer', 'rejection']
      [@delivery.related].compact if @delivery.related.is_a?(TicketApplication)
    when ['TicketApplicationMailer', 'rsvp_invitation']
      return unless @delivery.related.is_a?(TicketApplication)

      raw_token = @delivery.related.assign_rsvp_token!
      @delivery.related.update!(rsvp_status: :sent, rsvp_sent_at: Time.current)
      [@delivery.related, raw_token]
    when ['RsvpInvitationMailer', 'invitation_email']
      [@delivery.related, @delivery.metadata.to_h['reminder'] == true] if @delivery.related.is_a?(RsvpInvitation)
    when ['UserMailer', 'verification_code']
      return unless @delivery.related.is_a?(User)

      code = EmailVerification.create_for_user(@delivery.related)
      [@delivery.related, code]
    when ['UserMailer', 'password_reset']
      return unless @delivery.related.is_a?(User)

      raw_token = PasswordReset.issue_for!(@delivery.related)
      [@delivery.related, raw_token]
    end
  end
end
