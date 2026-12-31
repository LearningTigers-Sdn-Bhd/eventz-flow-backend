module V1
  # Who is invited to an event, and what they answered.
  class RsvpInvitationsController < ApplicationController
    before_action :authenticate_user!
    before_action :set_event
    before_action :require_feature
    before_action :set_invitation, only: %i[update destroy]

    # GET /v1/events/:event_id/rsvp_invitations?group=&q=&page=&per_page=
    def index
      authorize RsvpInvitation.new(event: @event)
      scope = invitations.in_group(params[:group])
      scope = scope.search(params[:q]) if params[:q].present?
      order = params[:group] == 'declined' ? { responded_at: :desc, id: :desc } : { id: :desc }
      pagy, records = pagy(scope.includes(:ticket, :email_deliveries).order(order),
                           page: pagination_params[:page] || 1, limit: pagination_params[:per_page] || 25)
      render json: { data: RsvpInvitationSerializer.rows(records.map { |i| i.tap { i.event = @event } }, with_link: manager?),
                     summary: summary, custom_fields: custom_fields.list, pagination: pagy_metadata(pagy) }
    end

    # POST /v1/events/:event_id/rsvp_invitations
    # { invitations: [{ email, name, phone, custom_fields_data: { key: value } }] }
    def create
      authorize RsvpInvitation.new(event: @event)
      rows = params.permit(invitations: [:email, :name, :phone, { custom_fields_data: {} }])[:invitations] || []
      if rows.empty? || rows.size > Rsvp::Importer::MAX_ROWS
        return render json: { error: "Add between 1 and #{Rsvp::Importer::MAX_ROWS} people at a time" },
                      status: :unprocessable_content
      end

      render json: Rsvp::Importer.new(@event, rows, created_by: current_user).call, status: :created
    end

    # PATCH /v1/events/:event_id/rsvp_invitations/:id
    def update
      authorize @invitation
      attrs = params.permit(:email, :name, :phone, custom_fields_data: {})
      # Answers to fields the event no longer has are not in the form, so keep them.
      if attrs.key?(:custom_fields_data)
        attrs[:custom_fields_data] = @invitation.custom_fields_data.except(*custom_fields.list.pluck(:key))
                                                .merge(custom_fields.clean(attrs[:custom_fields_data]))
      end
      if @invitation.update(attrs)
        render json: RsvpInvitationSerializer.row(@invitation)
      else
        render json: { errors: @invitation.errors.full_messages }, status: :unprocessable_content
      end
    end

    # DELETE /v1/events/:event_id/rsvp_invitations/:id - their link stops working, any ticket stays
    def destroy
      authorize @invitation
      @invitation.destroy!
      head :no_content
    end

    # POST /v1/events/:event_id/rsvp_invitations/deliver
    # { channels: ["email", "whatsapp"], ids: [], remind: ["no_reply", "accepted"], preview: false }
    # Only reaches people not invited yet, plus the groups in remind. Leave ids out for everyone.
    # preview returns the counts and sends nothing.
    def deliver
      authorize RsvpInvitation.new(event: @event)
      sender = Rsvp::Sender.new(@event, channels: params[:channels], ids: params[:ids], remind: params[:remind])
      result = params[:preview] == true ? sender.preview : sender.call
      return render json: { error: result[:error] }, status: :unprocessable_content if result[:error]

      render json: result, status: params[:preview] == true ? :ok : :accepted
    end

    # GET /v1/events/:event_id/rsvp_invitations/export?group=
    def export
      authorize RsvpInvitation.new(event: @event)
      workbook = Rsvp::ReportWorkbook.new(@event, group: params[:group].presence)
      send_data workbook.call, filename: workbook.filename,
                               type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
    end

    private

    def manager? = policy(RsvpInvitation.new(event: @event)).update?

    def set_event
      @event = Event.with_deleted.find(params[:event_id])
    end

    def require_feature
      return if @event.use_rsvp?

      render json: { error: 'RSVP is not enabled for this event' }, status: :forbidden
    end

    def invitations = @event.rsvp_invitations

    def custom_fields = @custom_fields ||= Rsvp::CustomFields.new(@event)

    def set_invitation
      @invitation = invitations.find(params[:id])
    end

    def summary
      counts = RsvpInvitation::GROUPS.transform_values { |filter| filter.call(invitations).count }
      counts.merge('total' => counts.values.sum)
    end
  end
end
