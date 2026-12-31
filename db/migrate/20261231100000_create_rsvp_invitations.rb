class CreateRsvpInvitations < ActiveRecord::Migration[8.0]
  def change
    add_column :events, :use_rsvp, :boolean, default: false, null: false

    create_table :rsvp_settings do |t|
      t.references :event, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.string :registration_url
      t.string :rsvp_page_url
      t.datetime :reply_deadline
      t.string :email_subject
      t.text :email_message
      t.string :whatsapp_webhook_url
      t.text :webhook_secret, null: false
      t.timestamps
    end

    create_table :rsvp_invitations do |t|
      t.references :event, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :ticket, foreign_key: { on_delete: :nullify }
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }, index: false
      t.uuid :public_id, null: false, default: -> { 'gen_random_uuid()' }
      t.string :email, null: false
      t.string :name
      t.string :phone
      # Same shape as tickets.custom_fields_data.
      t.jsonb :custom_fields_data, null: false, default: {}
      t.integer :status, null: false, default: 0
      t.datetime :responded_at
      t.string :responded_via
      t.text :decline_reason
      # What the ticket was before a decline cancelled it, so accepting again can restore it.
      t.string :canceled_ticket_status
      t.datetime :email_sent_at
      t.string :whatsapp_status
      t.datetime :whatsapp_sent_at
      t.string :whatsapp_error
      t.timestamps
      t.index %i[event_id email], unique: true
      t.index %i[event_id status]
      t.index :public_id, unique: true
    end

    # Every answer ever given. The invitation itself holds the latest one.
    create_table :rsvp_responses do |t|
      t.references :rsvp_invitation, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.string :answer, null: false
      t.string :via, null: false
      t.text :reason
      t.string :external_id
      t.datetime :replied_at, null: false
      t.datetime :created_at, null: false
      t.index %i[rsvp_invitation_id external_id], unique: true, name: 'idx_rsvp_responses_external_id'
    end
  end
end
