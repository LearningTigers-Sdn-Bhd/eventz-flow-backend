module Rsvp
  # The details an event asks for besides name, email and phone: its own custom
  # fields, plus those of its open registration forms and their ticket types.
  class CustomFields
    MAX_LENGTH = 1000

    def initialize(event)
      @event = event
    end

    # [{ key:, label:, only_for: }]; only_for names the ticket types that ask, nil when everyone is asked.
    def list
      @list ||= (asked_of_everyone + asked_by_ticket_type).uniq { |field| field[:key] }
                                                          .reject { |field| internal?(field[:key]) }
    end

    # Keeps known fields with an answer, as text.
    def clean(values)
      values = values.to_h.stringify_keys
      list.filter_map do |field|
        value = values[field[:key]]
        text = value.to_s.strip if value.is_a?(String) || value.is_a?(Numeric)
        [field[:key], text.first(MAX_LENGTH)] if text.present?
      end.to_h
    end

    private

    def forms
      @forms ||= @event.registration_forms.where.not(status: :closed).order(:position, :created_at)
                       .includes(registration_form_ticket_types: :ticket_type).to_a
    end

    def asked_of_everyone
      event_fields = @event.labels_data.to_h.map { |key, label| { key: key, label: label.presence || key.humanize, only_for: nil } }
      event_fields + forms.flat_map(&:custom_labels_data).map { |field| entry(field) }
    end

    def asked_by_ticket_type
      asked = forms.flat_map(&:registration_form_ticket_types).flat_map do |mapping|
        mapping.custom_labels_data.map { |field| [field, mapping.ticket_type&.name] }
      end
      asked.group_by { |field, _name| field['key'] }.values.map do |same|
        entry(same.first.first, only_for: same.filter_map(&:last).uniq.join(', ').presence)
      end
    end

    def entry(field, only_for: nil)
      { key: field['key'].to_s, label: field['label'].presence || field['key'].to_s.humanize, only_for: only_for }
    end

    def internal?(key) = key.blank? || key.start_with?('_') || Ticket::RESERVED_CUSTOM_FIELD_KEYS.include?(key)
  end
end
