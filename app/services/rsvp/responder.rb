module Rsvp
  # Records an answer, whichever channel it came from. One record per person, so
  # email and WhatsApp stay in sync: the newest answer wins.
  class Responder
    Result = Struct.new(:outcome, :error, keyword_init: true) do
      def success? = error.nil?
    end

    ANSWERS = { 'accept' => :accepted, 'decline' => :declined }.freeze

    def self.call(...) = new(...).call

    def initialize(invitation, answer:, via:, reason: nil, name: nil, external_id: nil, replied_at: nil)
      @invitation = invitation
      @answer = answer.to_s
      @via = via
      @reason = reason.to_s.strip.presence&.truncate(1000)
      @name = name.to_s.strip.presence&.truncate(255)
      @external_id = external_id.presence
      # A sender's clock running ahead must not make later answers look old.
      @replied_at = [replied_at, Time.current].compact.min
    end

    def call
      return failure('Answer must be accept or decline') unless ANSWERS.key?(@answer)

      result = @invitation.with_lock { record }
      # After the lock commits, so the mail job never sees the old ticket.
      send_ticket if @restored
      result
    rescue ActiveRecord::RecordInvalid => e
      failure(e.record.errors.full_messages.to_sentence)
    rescue ActiveRecord::RecordNotUnique
      failure('Those registration details are now used by another ticket. Please contact the organizer.')
    end

    private

    attr_reader :invitation

    def record
      return Result.new(outcome: 'duplicate') if @external_id && invitation.responses.exists?(external_id: @external_id)
      return Result.new(outcome: 'outdated') if invitation.responded_at && @replied_at < invitation.responded_at
      return failure('Replies are closed for this event') if invitation.event.rsvp_closed?

      invitation.ticket ||= only_ticket_for_email
      error = @answer == 'decline' ? cancel_ticket : restore_ticket
      return error if error

      invitation.name ||= @name
      invitation.update!(status: ANSWERS[@answer], responded_at: @replied_at, responded_via: @via,
                         decline_reason: @answer == 'decline' ? @reason : nil)
      invitation.responses.create!(answer: @answer, via: @via, reason: @reason, external_id: @external_id, replied_at: @replied_at)
      Result.new(outcome: 'recorded')
    end

    # Someone may hold several tickets for other people under one email. Then we
    # can't tell which is theirs, so none is touched.
    def only_ticket_for_email
      tickets = invitation.event.tickets.where(attendee_email_norm: invitation.email)
                          .where.not(status: %i[canceled refunded]).limit(2).to_a
      tickets.first if tickets.one?
    end

    def cancel_ticket
      ticket = invitation.live_ticket
      return if ticket.nil?
      return failure('This person has already checked in') if ticket.checked_in?
      # Money is involved, or a group leader's email is on everyone's ticket: the
      # organizer decides. The Declined page flags tickets that are still valid.
      return if ticket.ticket_type.price.positive? || shares_email?(ticket)

      invitation.canceled_ticket_status = ticket.status
      ticket.status = :canceled
      # Legacy contact details must not stop someone from declining (as in ScanGate.persist!).
      ticket.save!(validate: false)
      nil
    end

    def shares_email?(ticket)
      ticket.attendee_email_norm.present? &&
        invitation.event.tickets.where(attendee_email_norm: ticket.attendee_email_norm)
                  .where.not(id: ticket.id).where.not(status: %i[canceled refunded]).exists?
    end

    # Only undoes our own cancellation, never one made by the organizer.
    def restore_ticket
      ticket = invitation.ticket
      # Restored by the organizer meanwhile: if they cancel it later, that is their decision.
      invitation.canceled_ticket_status = nil unless ticket&.canceled?
      return if invitation.canceled_ticket_status.blank?
      return failure('This event is now full') unless ticket.ticket_type.available_for_purchase?

      ticket.update!(status: invitation.canceled_ticket_status)
      invitation.canceled_ticket_status = nil
      @restored = ticket
      nil
    end

    def send_ticket
      return unless @restored.paid? && @restored.attendee_email.present?

      EmailDelivery::AuditedDelivery.deliver_later(
        mailer_name: 'TicketMailer', mailer_action: 'confirmation_email', args: [@restored], related: @restored
      )
    end

    def failure(message) = Result.new(outcome: 'rejected', error: message)
  end
end
