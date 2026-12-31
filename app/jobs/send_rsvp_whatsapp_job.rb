require 'net/http'

# Asks the event's WhatsApp service (SalesCatalyst) to message one invitee.
# The payload and signature are documented in docs/modules/RSVP.md.
class SendRsvpWhatsappJob < ApplicationJob
  queue_as :webhooks

  class Retryable < StandardError; end

  TIMEOUT = 10
  NETWORK_ERRORS = [SocketError, SystemCallError, Net::OpenTimeout, Net::ReadTimeout, OpenSSL::SSL::SSLError, EOFError].freeze

  retry_on Retryable, wait: :polynomially_longer, attempts: 5 do |job, error|
    RsvpInvitation.where(id: job.arguments.first).update_all(whatsapp_status: 'failed', whatsapp_error: error.message)
  end

  # webhook_id stays the same across retries, so the receiver can drop repeats.
  def perform(invitation_id, reminder, webhook_id)
    invitation = RsvpInvitation.find_by(id: invitation_id)
    setting = invitation&.event&.rsvp_setting
    return if setting&.whatsapp_webhook_url.blank? || !invitation.event.use_rsvp?

    response = post(setting, payload(invitation, reminder, webhook_id).to_json)
    code = response.code.to_i
    raise Retryable, "WhatsApp service answered #{code}" if code == 429 || code >= 500
    return finish(invitation, 'failed', "WhatsApp service answered #{code}") unless response.is_a?(Net::HTTPSuccess)

    finish(invitation, 'sent')
  rescue AiIntegrations::NetworkGuard::Blocked
    finish(invitation, 'failed', 'The webhook address could not be reached or is not public')
  rescue *NETWORK_ERRORS => e
    raise Retryable, "WhatsApp service could not be reached (#{e.class})"
  end

  private

  def finish(invitation, status, error = nil)
    # Not if the phone was corrected meanwhile: this result is about the old number.
    RsvpInvitation.where(id: invitation.id, phone: invitation.phone).update_all(whatsapp_status: status, whatsapp_error: error)
  end

  def payload(invitation, reminder, webhook_id)
    event = invitation.event
    {
      event_type: reminder ? 'rsvp.reminder' : 'rsvp.invitation', webhook_id: webhook_id,
      timestamp: Time.current.iso8601, api_version: 'v1',
      data: {
        invitation_id: invitation.public_id, name: invitation.name, phone: invitation.phone, email: invitation.email,
        status: invitation.group,
        rsvp_url: invitation.rsvp_url(via: 'whatsapp'),
        accept_url: invitation.rsvp_url(via: 'whatsapp', answer: 'accept'),
        decline_url: invitation.rsvp_url(via: 'whatsapp', answer: 'decline'),
        event: { id: event.id, title: event.title, start_date: event.start_date&.iso8601, end_date: event.end_date&.iso8601,
                 venue_name: event.venue_name, venue_address: event.venue_address }
      }
    }
  end

  def post(setting, body)
    uri = URI.parse(setting.whatsapp_webhook_url)
    timestamp = Time.current.to_i
    request = Net::HTTP::Post.new(uri.request_uri, 'Content-Type' => 'application/json')
    request[Rsvp::WebhookSignature::TIMESTAMP_HEADER] = timestamp.to_s
    request[Rsvp::WebhookSignature::HEADER] = Rsvp::WebhookSignature.sign(setting.webhook_secret, timestamp, body)
    request.body = body
    # Pinned to the checked address, so DNS can't change in between. Development may use localhost.
    address = AiIntegrations::NetworkGuard.pick_safe_address(uri.host) unless Rails.env.development?
    Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == 'https', ipaddr: address,
                                            open_timeout: TIMEOUT, read_timeout: TIMEOUT) { |http| http.request(request) }
  end
end
