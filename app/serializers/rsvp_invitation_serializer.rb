class RsvpInvitationSerializer
  include JSONAPI::Serializer

  attributes :id, :email, :name, :phone, :custom_fields_data, :group, :responded_at, :responded_via,
             :decline_reason, :email_status, :email_sent_at, :whatsapp_status, :whatsapp_sent_at, :whatsapp_error

  # Whoever holds the link can answer for the person, so only those who manage the list get it.
  attribute(:link, if: ->(_invitation, params) { params[:with_link] }) { |invitation| invitation.rsvp_url }
  attribute :ticket do |invitation|
    ticket = invitation.ticket
    # still_valid on a declined invitation: paid or shared, so the organizer has to decide.
    { public_id: ticket.public_id, status: ticket.status, still_valid: invitation.live_ticket.present? } if ticket
  end

  # Flat rows for the panel, which does not use the JSON:API envelope.
  def self.rows(invitations, with_link: false)
    new(invitations, params: { with_link: with_link }).serializable_hash[:data].map { |row| row[:attributes] }
  end

  def self.row(invitation) = rows([invitation], with_link: true).first
end
