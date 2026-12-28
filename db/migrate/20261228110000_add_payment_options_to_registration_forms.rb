class AddPaymentOptionsToRegistrationForms < ActiveRecord::Migration[8.0]
  def change
    # How people pay on this form. Defaults are in RegistrationForm.
    # e.g. { "online" => true, "manual" => true, "pay_later" => true, "bank_name" => "Maybank",
    #        "account_number" => "1234", "account_name" => "Acme Sdn Bhd" }
    add_column :registration_forms, :payment_options, :jsonb, default: {}, null: false
  end
end
