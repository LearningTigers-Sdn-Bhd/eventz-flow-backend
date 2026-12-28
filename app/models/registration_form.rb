class RegistrationForm < ApplicationRecord
  belongs_to :event
  has_many :registration_form_ticket_types, dependent: :destroy
  has_many :ticket_types, through: :registration_form_ticket_types
  has_many :pass_bundles, dependent: :restrict_with_error
  has_one :registration_form_rsvp_setting, dependent: :destroy

  # active: open for normal registration.
  # waiting_list: closed to normal registration, but submissions are still
  # accepted and stored as pending/waiting-list tickets.
  # closed: rejects new registrations outright, no waiting list.
  enum :status, { active: 0, waiting_list: 1, closed: 2 }

  # Whether each built-in field is required until an organizer changes it.
  BASE_FIELDS_REQUIRED = { 'attendee_name' => true, 'attendee_email' => true, 'attendee_phone' => false }.freeze

  validates :name, presence: true
  validates :slug, presence: true, uniqueness: { scope: :event_id }
  validate :custom_labels_data_must_be_array

  def base_field_required?(key)
    base_fields_data.fetch(key, {}).fetch('required', BASE_FIELDS_REQUIRED.fetch(key))
  end

  # Labels of the required fields a registration left blank. Tickets validate
  # their own name. A blank email is still accepted here, as it always was, for
  # microsites that don't collect one.
  def missing_required_fields(ticket_type:, attendee_phone:, custom_fields:)
    missing = []
    if base_field_required?('attendee_phone') && attendee_phone.blank?
      missing << (base_fields_data.dig('attendee_phone', 'label') || 'Phone number')
    end

    mapping = registration_form_ticket_types.find_by(ticket_type: ticket_type)
    fields = custom_labels_data + (mapping&.custom_labels_data || [])
    fields.each do |field|
      missing << field['label'] if field['required'] && custom_fields[field['key']].blank?
    end

    missing.uniq
  end

  private

  def custom_labels_data_must_be_array
    return if custom_labels_data.is_a?(Array)

    errors.add(:custom_labels_data, 'must be an array')
  end
end
