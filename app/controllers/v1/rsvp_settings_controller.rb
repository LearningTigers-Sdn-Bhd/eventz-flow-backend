module V1
  # RSVP texts, links and the WhatsApp webhook of one event. The secret is only
  # shown when it is generated; after that, responses carry its first characters.
  class RsvpSettingsController < ApplicationController
    FIELDS = %i[registration_url rsvp_page_url reply_deadline email_subject email_message whatsapp_webhook_url].freeze

    before_action :authenticate_user!
    before_action :set_setting

    # GET /v1/events/:event_id/rsvp_setting
    def show
      authorize @setting
      render json: payload
    end

    # PUT /v1/events/:event_id/rsvp_setting
    def update
      authorize @setting
      if @setting.update(params.permit(*FIELDS))
        render json: payload
      else
        render json: { errors: @setting.errors.full_messages }, status: :unprocessable_content
      end
    end

    # POST /v1/events/:event_id/rsvp_setting/secret - replaces the secret; the old one stops working
    def secret
      authorize @setting
      @setting.update!(webhook_secret: SecureRandom.hex(32))
      render json: payload.merge(webhook_secret: @setting.webhook_secret)
    end

    private

    def set_setting
      @event = Event.with_deleted.find(params[:event_id])
      return render json: { error: 'RSVP is not enabled for this event' }, status: :forbidden unless @event.use_rsvp?

      # Not built through the event: that would make the event look configured.
      @setting = @event.rsvp_setting || RsvpSetting.new(event: @event)
    end

    def payload
      @setting.slice(*FIELDS).merge(
        default_registration_url: RsvpInvitation.default_registration_url(@event),
        secret_prefix: @setting.persisted? ? @setting.webhook_secret.first(6) : nil,
        reply_webhook_path: "/v1/public/events/#{@event.id}/rsvp_webhook"
      )
    end
  end
end
