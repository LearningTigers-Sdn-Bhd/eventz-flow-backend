class SendRsvpInvitationsJob < ApplicationJob
  queue_as :mailers

  # A second click, or this job running again, must not message people twice.
  RESEND_AFTER = 5.minutes

  # Without `remind`, anyone who got a message since this was queued is left out too.
  def perform(event_id, ids, channels, remind = false)
    RsvpInvitation.where(event_id: event_id, id: ids).includes(:event, :email_deliveries).find_each do |invitation|
      # Read before claiming: the claim itself sets the times this looks at.
      reminder = invitation.contacted?
      next if reminder && !remind

      if channels.include?('email') && claim(invitation, :email_sent_at, failed: invitation.email_failed?)
        send_email(invitation, reminder)
      end
      next unless channels.include?('whatsapp') && invitation.phone.present? &&
                  claim(invitation, :whatsapp_sent_at, failed: invitation.whatsapp_status == 'failed')

      invitation.update_columns(whatsapp_status: 'queued', whatsapp_error: nil)
      SendRsvpWhatsappJob.perform_later(invitation.id, reminder, SecureRandom.uuid)
    end
  end

  private

  # A failed message can go again at once. Matching the time we read lets only one of two jobs do it.
  def claim(invitation, column, failed:)
    scope = RsvpInvitation.where(id: invitation.id)
    free = scope.where(column => nil).or(scope.where(column => ...RESEND_AFTER.ago))
    free = free.or(scope.where(column => invitation[column])) if failed
    free.update_all(column => Time.current).positive?
  end

  def send_email(invitation, reminder)
    # This email replaces earlier failures, so their automatic retry must not send another.
    invitation.email_deliveries.where(status: 'failed').update_all(next_retry_at: nil)
    EmailDelivery::AuditedDelivery.deliver_later(
      mailer_name: 'RsvpInvitationMailer', mailer_action: 'invitation_email', args: [invitation, reminder],
      related: invitation, metadata: { source: 'rsvp', reminder: reminder }
    )
  end
end
