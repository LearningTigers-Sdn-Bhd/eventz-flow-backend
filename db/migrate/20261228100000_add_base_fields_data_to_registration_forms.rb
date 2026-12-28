class AddBaseFieldsDataToRegistrationForms < ActiveRecord::Migration[8.0]
  def change
    # Label and required overrides for name, email and phone. Defaults are not stored.
    # e.g. { "attendee_phone" => { "label" => "WhatsApp number", "required" => true } }
    add_column :registration_forms, :base_fields_data, :jsonb, default: {}, null: false
  end
end
