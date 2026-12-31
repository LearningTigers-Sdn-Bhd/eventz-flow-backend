class Ticket < ApplicationRecord
  include TimeSeriesAnalytics

  # Custom-field keys that must be unique per event (backed by partial unique
  # indexes idx_tickets_unique_* — the validation is the readable message, the
  # index is the race-proof backstop).
  UNIQUE_CUSTOM_FIELD_KEYS = %w[membership_no ic_passport_no no_ic].freeze

  # Allowed document slots for public registration uploads.
  DOCUMENT_KEYS = %w[passport_copy photo_1 photo_2 indemnity_form signature].freeze

  # Server-written custom_fields_data keys — stripped from all client input.
  RESERVED_CUSTOM_FIELD_KEYS = %w[_indemnity _terms_agreement car_registration_number].freeze

  # --- Callbacks ---
  # Ensure public_id is set before any presence validations run on create.
  before_validation :set_public_id, on: :create
  before_validation :normalize_attendee_fields
  before_validation :lock_event_membership_uniqueness
  before_save :lock_event_membership_uniqueness
  before_validation :mirror_event_multi_ticket_flag
  after_update :sync_vehicle_registration_category, if: :saved_change_to_ticket_type_id?
  after_destroy :destroy_orphaned_vehicle_registration, if: :vehicle_registration_id?

  # --- Associations ---
  # In modern Rails, belongs_to implies presence validation by default.
  # We'll use explicit ID validation below for clarity/troubleshooting consistency.
  belongs_to :event
  belongs_to :ticket_type
  belongs_to :pass_bundle, optional: true
  belongs_to :ticket_group, optional: true
  belongs_to :vehicle_registration, optional: true
  belongs_to :user, optional: true
  # belongs_to :order, optional: true
  belongs_to :scanned_by, class_name: 'User', foreign_key: 'scanned_by_id', optional: true
  has_one :ticket_payment, dependent: :destroy
  has_one :ticket_application, dependent: :destroy
  
  # Delegation for payment details to expose them directly on the Ticket object (for flat API)
  # Uses build_ticket_payment if it doesn't exist yet to support updates
  delegate :payment_method, :payment_method=, :payment_screenshot_url, :payment_screenshot_url=, 
           :gateway_payment_id, :gateway_payment_id=, to: :payment_record, allow_nil: true
  
  # Alias gateway_payment_id to transaction_id to match frontend expectations
  alias_method :transaction_id, :gateway_payment_id
  alias_method :transaction_id=, :gateway_payment_id=

  has_many :voucher_usages, as: :redeemer, dependent: :destroy
  has_many :voucher_redemption_logs, as: :redeemer, dependent: :destroy
  has_many :event_leads, as: :leadable, dependent: :destroy
  has_many :event_reminder_logs, dependent: :destroy
  has_many :scan_logs, as: :scannable, dependent: :destroy
  
  has_many_attached :registration_documents, dependent: :purge_later

  has_many :table_assignments, dependent: :destroy
  has_many :assigned_tables, through: :table_assignments, source: :plan_object
  has_one :event_seating_group_member, as: :participant, dependent: :destroy

  # --- Enums ---
  enum :status, { purchased: 0, scanned: 1, refunded: 2, canceled: 3, pending_payment: 4 }
  enum :payment_status, { pending: 0, paid: 1, failed: 2, refunded_payment: 3 }

  # --- Soft Delete Scopes ---
  # `with_deleted` and `only_deleted` use `unscope(where: :deleted_at)` rather
  # than `unscoped` so they only strip the soft-delete filter from the chain
  # they're called on. Calling `unscoped` here would also wipe any preceding
  # `where`/`policy_scope`/`event` filters applied by the caller, which has
  # caused cross-event ticket leakage when used inside a tenant-scoped query.
  default_scope { where(deleted_at: nil) }
  scope :with_deleted, -> { unscope(where: :deleted_at) }
  scope :only_deleted, -> { unscope(where: :deleted_at).where.not(deleted_at: nil) }

  # --- Validations ---

  # Explicitly validate foreign keys for clear error messages.
  validates :event_id, presence: true
  validates :ticket_type_id, presence: true

  # The original `validates :public_id, presence: true` caused issues because
  # the value wasn't set when FactoryBot tried to save.
  # We check presence only on :update, relying on the `before_validation` callback for creation.
  validates :public_id, presence: true, on: :update

  validates :attendee_name, presence: true
  validates :attendee_email, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true
  validates :attendee_phone, format: { with: /\A[+]?[\d\s\-()]+\z/, message: 'must be a valid phone number' },
                             allow_blank: true
  validates :status, presence: true # Although redundant with enum presence check, it's clear.
  validates :payment_status, presence: true
  validate :unique_custom_fields_within_event

  # --- Scopes ---
  scope :checked_in, -> { where(checked_in: true) }
  scope :active, -> { where(status: %i[purchased scanned]) }
  scope :unscanned, -> { active.where(checked_in: false) }
  scope :unassigned, -> { left_outer_joins(:table_assignments).where(table_assignments: { id: nil }) }
  scope :unassigned_in_plan, ->(plan) {
    where.not(id: joins(:table_assignments).joins(table_assignments: :plan_object).where(plan_objects: { plan_id: plan.id }).select(:id))
  }
  scope :within_date_range, ->(range) { where(created_at: range) }

  after_commit :send_webhook_notification, on: %i[create update]
  after_commit :send_confirmation_email, if: :should_send_confirmation?
  after_create_commit { RsvpInvitation.link_ticket(self) if event.use_rsvp? }
  # Also when an already cancelled ticket is cancelled or rejected again. An RSVP decline notes its own afterwards.
  after_update -> { RsvpInvitation.forget_cancellation(self) }, if: -> { canceled? || saved_change_to_status? }
  after_commit :auto_assign_ticket_group, on: %i[create update], if: :auto_assign_ticket_group?

  attr_accessor :skip_webhooks
  attr_accessor :suppress_confirmation_email

  # --- Class Methods ---
  def self.total_revenue_cents
    joins(:ticket_type).sum('(ticket_types.price * 100.0)')
  end

  def send_webhook_notification
    return if skip_webhooks
    return unless event.webhook_url.present?

    event_type = determine_event_type
    return if event_type.nil?

    # For updates, skip if nothing significant changed
    return if event_type == 'ticket.updated' && !significant_changes?

    payload = build_webhook_payload(event_type)
    event.webhook_urls.each do |url|
      WebhookSenderJob.perform_later(url, payload)
    end
  end

  # --- Soft Delete Methods ---
  def archive
    update(deleted_at: Time.current)
  end

  def restore
    self.class.unscoped.find(id).update(deleted_at: nil)
  end

  def delete
    # Use unscoped to properly destroy soft-deleted record
    Ticket.unscoped do
      Ticket.unscoped.find(id).destroy!
    end
  end

  def exhibitor_ticket_type?
    ticket_type&.name.to_s.match?(/exhibitor/i)
  end

  # Tells same-name people apart on a winner screen: phone, else email, else nil
  def draw_contact
    attendee_phone.presence || attendee_email.presence
  end

  # Uploaded documents (IC/passport copy, selfie, etc.) for admin display.
  def registration_documents_data
    registration_documents.map do |attachment|
      {
        key: attachment.blob.metadata['document_key'],
        filename: attachment.blob.filename.to_s,
        url: Rails.application.routes.url_helpers.rails_blob_url(attachment, only_path: true)
      }
    end
  end

  # Which sub-form (e.g. Expedition A) the participant registered under, when
  # the ticket is tied to a vehicle registration.
  def vehicle_registration_data
    return nil unless vehicle_registration

    {
      plate: vehicle_registration.plate,
      registration_form_id: vehicle_registration.registration_form_id,
      registration_form_name: vehicle_registration.registration_form&.name,
      registration_form_slug: vehicle_registration.registration_form&.slug
    }
  end

  # --- Private Methods ---
  private

  def sync_vehicle_registration_category
    VehicleRegistrationTicketTypeSync.call(self)
  end

  # Hard-deleting the last ticket on a car would strand its row and keep the
  # plate blocked. Unscoped: a soft-deleted ticket still owns the car. A car
  # can be shared (driver + co-driver), so only the last reference cleans up.
  def destroy_orphaned_vehicle_registration
    return if Ticket.unscoped.where(vehicle_registration_id: vehicle_registration_id).exists?

    VehicleRegistration.where(id: vehicle_registration_id).destroy_all
  end

  def set_public_id
    # Generates a UUID only if it hasn't been set by the database or another source.
    self.public_id ||= SecureRandom.uuid
  end

  def mirror_event_multi_ticket_flag
    return if event.blank?

    self.allow_multiple_tickets_per_email = event.allow_multiple_tickets_per_email?
  end

  # Hold a shared event-row lock through the save so a concurrent toggle cannot
  # leave this ticket with an outdated flag outside the unique index.
  def lock_event_membership_uniqueness
    return if event_id.blank?

    self.require_unique_membership_numbers = Event.unscoped.where(id: event_id)
                                                  .lock('FOR SHARE')
                                                  .pick(:require_unique_membership_numbers)
  end

  def unique_custom_fields_within_event
    return if event_id.blank?
    UNIQUE_CUSTOM_FIELD_KEYS.each do |key|
      next if key == 'membership_no' ? !require_unique_membership_numbers? : allow_multiple_tickets_per_email?
      value = custom_fields_data.to_h[key].to_s.strip
      next if value.blank?

      taken = Ticket.where(event_id: event_id)
                    .where.not(id: id)
                    .where.not(status: :canceled)
                    .where('lower(custom_fields_data->>?) = ?', key, value.downcase)
                    .exists?
      errors.add(:base, "#{key.humanize} #{value} is already registered for this event") if taken
    end
  end

  def normalize_attendee_fields
    # Title-case attendee_name for display while keeping a normalized key for dedupe/indexes
    self.attendee_name = titleize_name(attendee_name) if attendee_name.present?

    if has_attribute?(:attendee_name_norm) && (will_save_change_to_attendee_name? || attendee_name_norm.blank?)
      self.attendee_name_norm = normalize_name_key(attendee_name)
    end
    if has_attribute?(:attendee_email_norm) && (will_save_change_to_attendee_email? || attendee_email_norm.blank?)
      self.attendee_email_norm = normalize_email_key(attendee_email)
    end
    return unless has_attribute?(:attendee_phone_norm)

    return unless will_save_change_to_attendee_phone? || attendee_phone_norm.blank?

    self.attendee_phone_norm = normalize_phone_key(attendee_phone)
  end

  def titleize_name(value)
    value.to_s.strip.split(/\s+/).map { |w| w.downcase.capitalize }.join(' ')
  end

  def normalize_name_key(value)
    key = value.to_s.strip.gsub(/\s+/, ' ').downcase
    key.presence
  end

  def normalize_email_key(value)
    key = value.to_s.strip.downcase
    key.presence
  end

  def normalize_phone_key(value)
    digits = value.to_s.gsub(/\D+/, '')
    digits.presence
  end

  def determine_event_type
    return 'ticket.created' if previous_changes[:id].present?

    # Specific update events
    return 'ticket.scanned' if previous_changes[:checked_in] == [false, true]
    return 'ticket.refunded' if previous_changes[:status]&.last == 2  # refunded enum value
    return 'ticket.canceled' if previous_changes[:status]&.last == 3  # canceled enum value
    return 'ticket.payment_confirmed' if previous_changes[:payment_status] == [0, 1] # pending to paid

    'ticket.updated'
  end

  def build_webhook_payload(event_type)
    # For creation, send full data. For updates, send minimal data + changes
    is_creation = event_type == 'ticket.created'

    payload = {
      event_type: event_type,
      webhook_id: SecureRandom.uuid,
      timestamp: Time.now.utc.iso8601,
      api_version: 'v1',

      ticket: {
        id: id,
        public_id: self.public_id,
        role: role,
        status: status,
        payment_status: payment_status,
        attendee_name: attendee_name,
        attendee_email: attendee_email,
        attendee_phone: attendee_phone,
        custom_fields: custom_fields_data
      },

      ticket_type: {
        id: ticket_type.id,
        name: ticket_type.name,
        price: ticket_type.price.to_f
      },

      event: {
        id: event.id,
        title: event.title
      }
    }

    # Include check_in_url if provided (from Thread local storage set in controller)
    payload[:check_in_url] = Thread.current[:check_in_url] if Thread.current[:check_in_url].present?

    # Rooms/groups for events that use them (badge printers print the name).
    # Left out (payload.compact drops nil) when the ticket has no group or the
    # event does not use groups, so other events' payloads are unchanged.
    payload[:ticket_group] = ticket_group && { id: ticket_group.id, name: ticket_group.name } if event.use_ticket_groups

    # Add scanned_by information if ticket was scanned by a user
    if scanned_by_id.present? && scanned_by
      payload[:scanned_by] = {
        id: scanned_by.id,
        full_name: scanned_by.full_name,
        email: scanned_by.email
      }
    end

    # Add full context on creation
    if is_creation
      payload[:ticket].merge!(
        checked_in: checked_in,
        check_in_at: check_in_at&.iso8601,
        created_at: created_at.iso8601
      )

      payload[:event].merge!(
        start_date: event.start_date&.iso8601,
        end_date: event.end_date&.iso8601,
        custom_labels: event.labels_data
      )
    else
      # Add changes for updates
      payload[:changes] = format_changes

      # Include check_in_at for scanned events
      if event_type == 'ticket.scanned'
        payload[:ticket][:checked_in] = checked_in
        payload[:ticket][:check_in_at] = check_in_at&.iso8601
        # Which app checked the guest in (`rfid_desk` for RfiDex). Read from
        # the persisted scan, because a thread-local set in the controller is
        # long gone by the time this after_commit callback runs. An import can
        # set checked_in without any scan, and then there is no source to name.
        source = scan_logs.order(:scanned_at, :id).first&.source
        payload[:scan_source] = source if source.present?
      end
    end

    payload.compact
  end

  def format_changes
    previous_changes.except('updated_at').transform_values do |change|
      {
        from: change[0],
        to: change[1]
      }
    end
  end

  def significant_changes?
    significant_fields = %w[status payment_status attendee_name attendee_email attendee_phone checked_in]
    (previous_changes.keys & significant_fields).any?
  end

  def auto_assign_ticket_group?
    ticket_group_id.nil? && paid? && (purchased? || scanned?) && !waiting_list? &&
      event.use_ticket_groups? && event.auto_assign_ticket_groups?
  end

  # A grouping problem must never block a registration or payment.
  # ponytail: re-reads the event's tickets per paid ticket, fine for normal sales,
  # move to a debounced job if huge imports with auto-assign on get slow.
  def auto_assign_ticket_group
    TicketGroupAssigner.assign_new!(event)
  rescue StandardError => e
    Rails.logger.error("[ticket_groups] auto-assign failed for event #{event_id}: #{e.message}")
  end

  def should_send_confirmation?
    return false if suppress_confirmation_email
    return false if attendee_email.blank?

    return true if previously_new_record? && paid? && purchased?

    saved_change_to_payment_status? && payment_status == 'paid' && purchased?
  end

  def send_confirmation_email
    EmailDelivery::AuditedDelivery.deliver_later(
      mailer_name: 'TicketMailer',
      mailer_action: 'confirmation_email',
      args: [self],
      related: self,
      dedupe: true
    )
  end

  # Helper method for delegation to handle creation of payment record on demand.
  # Public (not under the `private` above) — TicketsController#attach_payment_proof!
  # calls it directly to attach an admin-uploaded payment proof.
  public

  def payment_record
    ticket_payment || build_ticket_payment(amount: ticket_type&.price || 0)
  end

  # Waiting-list and bundle tickets are settled with the organizer instead.
  def payable_by_attendee?
    pending_payment? && (pending? || failed?) && !waiting_list && pass_bundle_id.nil? &&
      ticket_type.current_price.positive?
  end
end
