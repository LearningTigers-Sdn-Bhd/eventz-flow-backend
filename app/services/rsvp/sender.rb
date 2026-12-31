module Rsvp
  # Queues invitations for people not invited yet. Anyone else is only messaged if
  # their group is in `remind`, so inviting new people never bothers earlier ones.
  class Sender
    # Without a selection, people who registered or declined are never reminded.
    REMINDABLE = %w[no_reply accepted].freeze

    def initialize(event, channels:, ids: nil, remind: nil)
      @event = event
      @channels = Array(channels).map(&:to_s) & RsvpInvitation::CHANNELS
      @ids = ids
      @remind = Array(remind).map(&:to_s)
    end

    # How many people are new, and how many could be reminded in each group.
    def preview
      { invitations: uninvited.size, reminders: remindable.transform_values(&:size) }
    end

    def call
      error = problem
      return { error: error } if error

      chosen = remindable.values_at(*@remind).compact.flatten
      reminded = chosen.reject { |invitation| just_messaged?(invitation) }
      return { error: 'They were messaged less than 5 minutes ago. Please wait before reminding them' } if chosen.any? && (uninvited + reminded).empty?

      targets = uninvited + reminded
      with_phone = targets.count { |invitation| invitation.phone.present? }
      SendRsvpInvitationsJob.perform_later(@event.id, targets.map(&:id), @channels, reminded.any?) if targets.any?
      { email: @channels.include?('email') ? targets.size : 0,
        whatsapp: @channels.include?('whatsapp') ? with_phone : 0,
        without_phone: @channels.include?('whatsapp') ? targets.size - with_phone : 0 }
    end

    private

    def problem
      return 'Choose email or WhatsApp' if @channels.empty?
      return 'Publish the event first. Nobody can register while it is a draft' if @event.draft?
      return 'Replies are closed for this event' if @event.rsvp_closed?
      if @channels.include?('whatsapp') && @event.rsvp_setting&.whatsapp_webhook_url.blank?
        return 'Add the WhatsApp webhook address in RSVP settings first'
      end
      return unless @channels.include?('email')

      setting = @event.event_email_setting
      'RSVP emails are turned off in this event\'s email settings' if setting && !setting.email_enabled?('RsvpInvitationMailer', 'invitation_email')
    end

    # The job drops these, so don't report them as being sent.
    def just_messaged?(invitation)
      @channels.all? { |channel| invitation["#{channel}_sent_at"]&.after?(SendRsvpInvitationsJob::RESEND_AFTER.ago) }
    end

    def uninvited = split.first

    def remindable
      groups = split.last.group_by(&:group)
      @ids.nil? ? groups.slice(*REMINDABLE) : groups
    end

    def split
      @split ||= recipients.includes(:email_deliveries, :ticket).partition { |invitation| invitation.no_reply? && !invitation.contacted? }
    end

    def recipients
      @ids.nil? ? @event.rsvp_invitations : @event.rsvp_invitations.where(id: Array(@ids).map(&:to_i))
    end
  end
end
