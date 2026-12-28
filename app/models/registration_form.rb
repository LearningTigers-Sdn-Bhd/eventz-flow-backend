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

  # Online payment only, until an organizer changes it.
  PAYMENT_SWITCHES = { 'online' => true, 'manual' => false, 'pay_later' => false }.freeze
  BANK_FIELDS = %w[bank_name account_number account_name].freeze

  validates :name, presence: true
  validates :slug, presence: true, uniqueness: { scope: :event_id }
  validate :custom_labels_data_must_be_array
  validate :payment_options_must_be_usable, if: :payment_options_changed?

  # The form a ticket was registered on. Tickets only record its slug, and older
  # ones not even that, so this is nil when several forms could match.
  def self.for_ticket(ticket)
    forms = ticket.ticket_type.registration_forms.where(event_id: ticket.event_id)
    slug = (ticket.custom_fields_data || {})['registration_mode']
    forms.find_by(slug: slug) || (forms.first if forms.one?)
  end

  # Bank details are only included while bank transfer is offered.
  def payment_settings
    switches = PAYMENT_SWITCHES.merge(payment_options.slice(*PAYMENT_SWITCHES.keys))
    switches['manual'] ? switches.merge(payment_options.slice(*BANK_FIELDS)) : switches
  end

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

  def payment_options_must_be_usable
    settings = payment_settings
    errors.add(:base, 'Choose at least one way to pay') unless settings['online'] || settings['manual']
    return unless settings['manual'] && BANK_FIELDS.any? { |field| settings[field].blank? }

    errors.add(:base, 'Bank name, account number and account name are required for bank transfer')
  end

  def custom_labels_data_must_be_array
    return if custom_labels_data.is_a?(Array)

    errors.add(:custom_labels_data, 'must be an array')
  end
end
