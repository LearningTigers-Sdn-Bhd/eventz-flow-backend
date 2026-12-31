module V1
  module Public
    # WhatsApp answers, sent by the event's WhatsApp service. Documented in docs/modules/RSVP.md.
    class RsvpWebhooksController < ApplicationController
      skip_before_action :authenticate_user!
      skip_before_action :require_verified_email!

      # POST /v1/public/events/:event_id/rsvp_webhook (the id, because slugs can change)
      # { invitation_id, answer: accept|decline, reply_id, reason, replied_at }
      def create
        event = Event.find_by(id: params[:event_slug])
        return render_error('Invalid signature') unless event&.use_rsvp? && signed_for?(event)

        body = JSON.parse(request.raw_post)
        return render_error('Body must be a JSON object') unless body.is_a?(Hash)

        invitation = event.rsvp_invitations.find_by(public_id: body['invitation_id'].to_s)
        return render_error('Invitation not found', status: :not_found) if invitation.nil?

        result = Rsvp::Responder.call(invitation, answer: body['answer'], via: 'whatsapp', reason: body['reason'],
                                                  external_id: body['reply_id'].to_s, replied_at: parse_time(body['replied_at']))
        return render_error(result.error) unless result.success?

        render json: { success: true, data: { outcome: result.outcome, status: invitation.group,
                                              registration_url: next_step(invitation) } }
      rescue JSON::ParserError
        render_error('Invalid JSON')
      rescue ArgumentError
        render_error('replied_at must be an ISO 8601 time')
      end

      private

      def signed_for?(event)
        setting = event.rsvp_setting
        setting.present? && Rsvp::WebhookSignature.valid?(
          secret: setting.webhook_secret, body: request.raw_post,
          timestamp: request.headers[Rsvp::WebhookSignature::TIMESTAMP_HEADER],
          signature: request.headers[Rsvp::WebhookSignature::HEADER]
        )
      end

      def parse_time(value)
        Time.iso8601(value.to_s) if value.present?
      end

      # Someone who said yes still has to register; the WhatsApp service sends them this.
      def next_step(invitation)
        invitation.registration_url(invitation.token(via: 'whatsapp')) if invitation.group == 'accepted'
      end

      def render_error(message, status: :unprocessable_content)
        render json: { success: false, message: message }, status: status
      end
    end
  end
end
