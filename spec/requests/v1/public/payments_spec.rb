require 'rails_helper'

RSpec.describe 'V1::Public::Payments', type: :request do
  include ActiveJob::TestHelper

  let(:event) { create(:event, status: :published) }
  let(:ticket_type) do
    create(:ticket_type, event: event, price: 120.0, status: :published, hidden: false)
  end

  let!(:pending_ticket) do
    create(
      :ticket,
      event: event,
      ticket_type: ticket_type,
      status: :pending_payment,
      payment_status: :pending
    )
  end

  let(:gateway_instance) { instance_double(Payments::RazorpayGateway, key_id: 'rzp_test_key') }

  before do
    allow(Payments::RazorpayGateway).to receive(:for_event).and_return(gateway_instance)
    allow(Payments::RazorpayGateway).to receive(:default).and_return(gateway_instance)
  end

  def record_order(ticket, order_id, tickets: [ticket])
    ticket.create_ticket_payment!(gateway: 'razorpay', amount: 0, status: 'pending', gateway_response: {
      'id' => order_id, 'order_ticket_ids' => { order_id => tickets.map(&:id) }
    })
  end

  describe 'POST /v1/public/events/:event_slug/payments/create_order' do
    it 'returns payment order payload for pending ticket' do
      allow(gateway_instance).to receive(:create_order).and_return(
        {
          'id' => 'order_sandbox_123',
          'amount' => 12_000,
          'currency' => 'MYR'
        }
      )

      post "/v1/public/events/#{event.slug}/payments/create_order", params: {
        ticket_public_id: pending_ticket.public_id
      }

      expect(response).to have_http_status(:ok)
      json = JSON.parse(response.body)
      expect(json['success']).to be(true)
      expect(json['data']['order_id']).to eq('order_sandbox_123')
      expect(json['data']['key_id']).to eq('rzp_test_key')
    end

    it 'charges group once when member tickets are free' do
      free_member_ticket_type = create(:ticket_type, event: event, price: 0, status: :published, hidden: false)
      leader_email = 'leader@golf.com'

      pending_ticket.update!(registered_by_email: leader_email, attendee_email: leader_email)

      create(
        :ticket,
        event: event,
        ticket_type: free_member_ticket_type,
        attendee_name: 'Member One',
        attendee_email: 'member1@golf.com',
        registered_by_email: leader_email,
        status: :pending_payment,
        payment_status: :pending
      )

      expect(gateway_instance).to receive(:create_order).with(
        hash_including(amount_subunits: 12_000)
      ).and_return(
        {
          'id' => 'order_sandbox_group_123',
          'amount' => 12_000,
          'currency' => 'MYR'
        }
      )

      post "/v1/public/events/#{event.slug}/payments/create_order", params: {
        ticket_public_id: pending_ticket.public_id
      }

      expect(response).to have_http_status(:ok)
      json = JSON.parse(response.body)
      expect(json['data']['amount']).to eq(12_000)
    end

    it 'does not include pending tickets from other registration forms that share the same leader email' do
      golf_leader_ticket_type = create(
        :ticket_type,
        event: event,
        name: 'Golf Flight Leader',
        price: 6000.0,
        status: :published,
        hidden: false
      )
      golf_member_ticket_type = create(
        :ticket_type,
        event: event,
        name: 'Golf Flight Member',
        price: 0.0,
        status: :published,
        hidden: false
      )
      conference_ticket_type = create(
        :ticket_type,
        event: event,
        name: 'Conference Delegate',
        price: 100.0,
        status: :published,
        hidden: false
      )
      golf_form = create(:registration_form, event: event, name: 'Golf', slug: 'golf')
      golf_form.ticket_types << golf_leader_ticket_type
      golf_form.ticket_types << golf_member_ticket_type
      conference_form = create(:registration_form, event: event, name: 'Conference', slug: 'conference')
      conference_form.ticket_types << conference_ticket_type

      leader_email = 'leader@example.com'
      golf_leader = create(
        :ticket,
        event: event,
        ticket_type: golf_leader_ticket_type,
        attendee_name: 'Golf Leader',
        attendee_email: leader_email,
        registered_by_email: leader_email,
        status: :pending_payment,
        payment_status: :pending
      )
      create(
        :ticket,
        event: event,
        ticket_type: golf_member_ticket_type,
        attendee_name: 'Golf Member',
        attendee_email: 'golf-member@example.com',
        registered_by_email: leader_email,
        status: :pending_payment,
        payment_status: :pending
      )
      conference_ticket = create(
        :ticket,
        event: event,
        ticket_type: conference_ticket_type,
        attendee_name: 'Conference Leader',
        attendee_email: 'conference@example.com',
        registered_by_email: leader_email,
        status: :pending_payment,
        payment_status: :pending
      )

      expect(gateway_instance).to receive(:create_order).with(
        hash_including(amount_subunits: 600_000)
      ).and_return(
        {
          'id' => 'order_scoped_group_123',
          'amount' => 600_000,
          'currency' => 'MYR'
        }
      )

      post "/v1/public/events/#{event.slug}/payments/create_order", params: {
        ticket_public_id: golf_leader.public_id
      }

      expect(response).to have_http_status(:ok)
      json = JSON.parse(response.body)
      expect(json['data']['amount']).to eq(600_000)
      expect(conference_ticket.reload.payment_status).to eq('pending')
    end

    it 'creates a payment order for a borneo conference upgrade without upgrading the exhibitor ticket yet' do
      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      create(
        :ticket_type,
        event: borneo_event,
        name: 'Exhibitor & Conference',
        price: 120.0,
        status: :published,
        hidden: false
      )
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        role: 'Exhibitor',
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        status: :purchased,
        payment_status: :paid
      )

      allow(gateway_instance).to receive(:create_order).and_return(
        {
          'id' => 'order_borneo_upgrade_123',
          'amount' => 12_000,
          'currency' => 'MYR',
          'notes' => {
            'ticket_public_id' => existing_ticket.public_id,
            'upgrade_target' => 'conference'
          }
        }
      )

      post "/v1/public/events/#{borneo_event.slug}/payments/create_order", params: {
        ticket_public_id: existing_ticket.public_id
      }

      expect(response).to have_http_status(:ok)
      json = JSON.parse(response.body)

      expect(json['data']['already_paid']).not_to be(true)
      expect(json['data']['order_id']).to eq('order_borneo_upgrade_123')
      expect(existing_ticket.reload.ticket_type).to eq(exhibitor_ticket_type)
    end

    it 'charges a conference upgrade using the selected conference ticket price and stores the originating form slug' do
      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      conference_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Conference Pass',
        price: 80.0,
        status: :published,
        hidden: false
      )
      combined_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Exhibitor & Conference',
        price: 120.0,
        status: :published,
        hidden: false
      )
      conference_form = create(:registration_form, event: borneo_event, name: 'Conferences', slug: 'conferences')
      conference_form.ticket_types << conference_ticket_type
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        role: 'Custom Exhibitor Role',
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        status: :purchased,
        payment_status: :paid
      )

      expect(gateway_instance).to receive(:create_order).with(
        amount_subunits: 8_000,
        receipt: existing_ticket.public_id,
        notes: {
          event_slug: borneo_event.slug,
          ticket_public_id: existing_ticket.public_id,
          upgrade_target: 'conference',
          form_slug: 'conferences',
          conference_ticket_type_id: conference_ticket_type.id.to_s
        }
      ).and_return(
        {
          'id' => 'order_borneo_upgrade_456',
          'amount' => 8_000,
          'currency' => 'MYR'
        }
      )

      post "/v1/public/events/#{borneo_event.slug}/payments/create_order", params: {
        ticket_public_id: existing_ticket.public_id,
        form_slug: 'conferences',
        ticket_type_id: conference_ticket_type.id
      }

      expect(response).to have_http_status(:ok)
      json = JSON.parse(response.body)

      expect(json['data']['amount']).to eq(8_000)
      expect(existing_ticket.reload.ticket_type).to eq(exhibitor_ticket_type)
      expect(combined_ticket_type.current_price.to_f).to eq(120.0)
    end
  end

  describe 'POST /v1/public/events/:event_slug/payments/verify' do
    it 'marks pending ticket as paid and purchased when signature valid' do
      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_sandbox_123').and_return(
        { 'id' => 'pay_sandbox_123', 'order_id' => 'order_sandbox_123', 'method' => 'card' }
      )

      record_order(pending_ticket, 'order_sandbox_123')

      post "/v1/public/events/#{event.slug}/payments/verify", params: {
        ticket_public_id: pending_ticket.public_id,
        razorpay_order_id: 'order_sandbox_123',
        razorpay_payment_id: 'pay_sandbox_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:ok)

      pending_ticket.reload
      expect(pending_ticket.payment_status).to eq('paid')
      expect(pending_ticket.status).to eq('purchased')
      expect(pending_ticket.ticket_payment.payment_method).to eq('card')
    end

    it 'rejects invalid signature' do
      allow(gateway_instance).to receive(:valid_signature?).and_return(false)

      post "/v1/public/events/#{event.slug}/payments/verify", params: {
        ticket_public_id: pending_ticket.public_id,
        razorpay_order_id: 'order_sandbox_123',
        razorpay_payment_id: 'pay_sandbox_123',
        razorpay_signature: 'invalid_signature'
      }

      expect(response).to have_http_status(:unprocessable_content)
      pending_ticket.reload
      expect(pending_ticket.payment_status).to eq('pending')
      expect(pending_ticket.status).to eq('pending_payment')
    end

    it 'marks only tickets from the same registration form as paid when batching by leader email' do
      golf_leader_ticket_type = create(
        :ticket_type,
        event: event,
        name: 'Golf Flight Leader',
        price: 6000.0,
        status: :published,
        hidden: false
      )
      golf_member_ticket_type = create(
        :ticket_type,
        event: event,
        name: 'Golf Flight Member',
        price: 0.0,
        status: :published,
        hidden: false
      )
      conference_ticket_type = create(
        :ticket_type,
        event: event,
        name: 'Conference Delegate',
        price: 100.0,
        status: :published,
        hidden: false
      )
      golf_form = create(:registration_form, event: event, name: 'Golf', slug: 'golf')
      golf_form.ticket_types << golf_leader_ticket_type
      golf_form.ticket_types << golf_member_ticket_type
      conference_form = create(:registration_form, event: event, name: 'Conference', slug: 'conference')
      conference_form.ticket_types << conference_ticket_type

      leader_email = 'leader@example.com'
      golf_leader = create(
        :ticket,
        event: event,
        ticket_type: golf_leader_ticket_type,
        attendee_name: 'Golf Leader',
        attendee_email: leader_email,
        registered_by_email: leader_email,
        status: :pending_payment,
        payment_status: :pending
      )
      golf_member = create(
        :ticket,
        event: event,
        ticket_type: golf_member_ticket_type,
        attendee_name: 'Golf Member',
        attendee_email: 'golf-member@example.com',
        registered_by_email: leader_email,
        status: :pending_payment,
        payment_status: :pending
      )
      conference_ticket = create(
        :ticket,
        event: event,
        ticket_type: conference_ticket_type,
        attendee_name: 'Conference Leader',
        attendee_email: 'conference@example.com',
        registered_by_email: leader_email,
        status: :pending_payment,
        payment_status: :pending
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_scoped_group_123').and_return(
        { 'id' => 'pay_scoped_group_123', 'order_id' => 'order_scoped_group_123', 'method' => 'card' }
      )

      record_order(golf_leader, 'order_scoped_group_123', tickets: [golf_leader, golf_member])

      post "/v1/public/events/#{event.slug}/payments/verify", params: {
        ticket_public_id: golf_leader.public_id,
        razorpay_order_id: 'order_scoped_group_123',
        razorpay_payment_id: 'pay_scoped_group_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:ok)
      expect(golf_leader.reload.payment_status).to eq('paid')
      expect(golf_leader.status).to eq('purchased')
      expect(golf_member.reload.payment_status).to eq('paid')
      expect(golf_member.status).to eq('purchased')
      expect(conference_ticket.reload.payment_status).to eq('pending')
      expect(conference_ticket.status).to eq('pending_payment')
      expect(conference_ticket.ticket_payment).to be_nil
    end

    it 'upgrades a borneo exhibitor ticket to the combined type only after successful verification' do
      ActionMailer::Base.deliveries.clear

      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      combined_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Exhibitor & Conference',
        price: 120.0,
        status: :published,
        hidden: false
      )
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        role: 'Custom Exhibitor Role',
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        status: :purchased,
        payment_status: :paid
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_upgrade_123').and_return(
        {
          'id' => 'pay_upgrade_123',
          'order_id' => 'order_upgrade_123',
          'method' => 'card',
          'notes' => {
            'ticket_public_id' => existing_ticket.public_id,
            'upgrade_target' => 'conference'
          }
        }
      )

      clear_enqueued_jobs

      perform_enqueued_jobs do
        post "/v1/public/events/#{borneo_event.slug}/payments/verify", params: {
          ticket_public_id: existing_ticket.public_id,
          razorpay_order_id: 'order_upgrade_123',
          razorpay_payment_id: 'pay_upgrade_123',
          razorpay_signature: 'valid_signature'
        }
      end

      expect(response).to have_http_status(:ok)
      expect(ActionMailer::Base.deliveries.size).to eq(1)
      expect(ActionMailer::Base.deliveries.last.body.encoded).to include('Exhibitor & Conference')

      existing_ticket.reload
      expect(existing_ticket.ticket_type).to eq(combined_ticket_type)
      expect(existing_ticket.public_id).to be_present
      expect(existing_ticket.payment_status).to eq('paid')
      expect(existing_ticket.status).to eq('purchased')
      expect(existing_ticket.role).to eq('Custom Exhibitor Role')
    end

    it 'does not send a grouped confirmation to a borneo upgrade ticket also sent its own upgrade email' do
      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      standard_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Standard',
        price: 50.0,
        status: :published,
        hidden: false
      )
      # Batch scoping (payment_scope_ticket_type_ids) falls back to the
      # representative ticket's registration form's ticket_type_ids — link
      # both types to one form so the sibling is picked up as part of the
      # same batch.
      form = create(:registration_form, event: borneo_event)
      create(:registration_form_ticket_type, registration_form: form, ticket_type: exhibitor_ticket_type)
      create(:registration_form_ticket_type, registration_form: form, ticket_type: standard_ticket_type)
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        registered_by_email: 'buyer@example.com',
        status: :purchased,
        payment_status: :paid
      )
      sibling_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: standard_ticket_type,
        attendee_name: 'Sibling Attendee',
        attendee_email: 'sibling@example.com',
        registered_by_email: 'buyer@example.com',
        status: :pending_payment,
        payment_status: :pending
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_batch_upgrade_123').and_return(
        {
          'id' => 'pay_batch_upgrade_123',
          'order_id' => 'order_batch_upgrade_123',
          'method' => 'card',
          'notes' => {
            'ticket_public_id' => existing_ticket.public_id,
            'upgrade_target' => 'conference'
          }
        }
      )
      allow(EmailDelivery::AuditedDelivery).to receive(:deliver_later)

      post "/v1/public/events/#{borneo_event.slug}/payments/verify", params: {
        ticket_public_id: existing_ticket.public_id,
        razorpay_order_id: 'order_batch_upgrade_123',
        razorpay_payment_id: 'pay_batch_upgrade_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:ok)
      expect(sibling_ticket.reload.payment_status).to eq('paid')

      expect(EmailDelivery::AuditedDelivery).to have_received(:deliver_later).exactly(2).times
      expect(EmailDelivery::AuditedDelivery).to have_received(:deliver_later).with(
        hash_including(mailer_action: 'group_confirmation_email', related: sibling_ticket)
      ).once
      expect(EmailDelivery::AuditedDelivery).to have_received(:deliver_later).with(
        hash_including(mailer_action: 'confirmation_email', related: existing_ticket)
      ).once
      expect(EmailDelivery::AuditedDelivery).not_to have_received(:deliver_later).with(
        hash_including(mailer_action: 'group_confirmation_email', related: existing_ticket)
      )
    end

    it 'marks conference-upgrade verification as paid and purchased even if the source exhibitor ticket was pending' do
      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      combined_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Exhibitor & Conference',
        price: 120.0,
        status: :published,
        hidden: false
      )
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        role: 'Custom Exhibitor Role',
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        status: :pending_payment,
        payment_status: :pending
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_upgrade_pending_123').and_return(
        {
          'id' => 'pay_upgrade_pending_123',
          'order_id' => 'order_upgrade_pending_123',
          'method' => 'card',
          'notes' => {
            'ticket_public_id' => existing_ticket.public_id,
            'upgrade_target' => 'conference'
          }
        }
      )

      post "/v1/public/events/#{borneo_event.slug}/payments/verify", params: {
        ticket_public_id: existing_ticket.public_id,
        razorpay_order_id: 'order_upgrade_pending_123',
        razorpay_payment_id: 'pay_upgrade_pending_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:ok)
      json = JSON.parse(response.body)

      expect(json.dig('data', 'payment_status')).to eq('paid')
      expect(json.dig('data', 'status')).to eq('purchased')

      existing_ticket.reload
      expect(existing_ticket.ticket_type).to eq(combined_ticket_type)
      expect(existing_ticket.payment_status).to eq('paid')
      expect(existing_ticket.status).to eq('purchased')
      expect(existing_ticket.role).to eq('Custom Exhibitor Role')
      expect(existing_ticket.ticket_payment).to be_present
    end

    it 'does not upgrade a borneo exhibitor ticket when verification fails' do
      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      create(
        :ticket_type,
        event: borneo_event,
        name: 'Exhibitor & Conference',
        price: 120.0,
        status: :published,
        hidden: false
      )
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        role: 'Custom Exhibitor Role',
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        status: :purchased,
        payment_status: :paid
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(false)

      post "/v1/public/events/#{borneo_event.slug}/payments/verify", params: {
        ticket_public_id: existing_ticket.public_id,
        razorpay_order_id: 'order_upgrade_123',
        razorpay_payment_id: 'pay_upgrade_123',
        razorpay_signature: 'invalid_signature'
      }

      expect(response).to have_http_status(:unprocessable_content)

      existing_ticket.reload
      expect(existing_ticket.ticket_type).to eq(exhibitor_ticket_type)
      expect(existing_ticket.payment_status).to eq('paid')
      expect(existing_ticket.status).to eq('purchased')
    end
  end

  describe 'POST /v1/public/events/:event_slug/payments/callback' do
    it 'queues one grouped confirmation per distinct attendee address for a payment batch' do
      registered_by_email = 'buyer@example.com'
      pending_ticket.update!(
        attendee_email: 'shared@example.com',
        registered_by_email: registered_by_email
      )
      create(
        :ticket,
        event: event,
        ticket_type: ticket_type,
        attendee_name: 'Shared Member',
        attendee_email: 'shared@example.com',
        registered_by_email: registered_by_email,
        status: :pending_payment,
        payment_status: :pending
      )
      create(
        :ticket,
        event: event,
        ticket_type: ticket_type,
        attendee_name: 'Distinct Member One',
        attendee_email: 'distinct-one@example.com',
        registered_by_email: registered_by_email,
        status: :pending_payment,
        payment_status: :pending
      )
      create(
        :ticket,
        event: event,
        ticket_type: ticket_type,
        attendee_name: 'Distinct Member Two',
        attendee_email: 'distinct-two@example.com',
        registered_by_email: registered_by_email,
        status: :pending_payment,
        payment_status: :pending
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_batch_123').and_return(
        { 'id' => 'pay_batch_123', 'order_id' => 'order_batch_123', 'method' => 'card' }
      )
      allow(EmailDelivery::AuditedDelivery).to receive(:deliver_later)

      record_order(pending_ticket, 'order_batch_123', tickets: event.tickets)

      post "/v1/public/events/#{event.slug}/payments/callback", params: {
        ticket_public_id: pending_ticket.public_id,
        razorpay_order_id: 'order_batch_123',
        razorpay_payment_id: 'pay_batch_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:found)
      expect(EmailDelivery::AuditedDelivery).to have_received(:deliver_later).exactly(3).times
      expect(EmailDelivery::AuditedDelivery).to have_received(:deliver_later).with(
        hash_including(mailer_name: 'TicketMailer', mailer_action: 'group_confirmation_email')
      ).exactly(3).times
      expect(EmailDelivery::AuditedDelivery).not_to have_received(:deliver_later).with(
        hash_including(mailer_action: 'confirmation_email')
      )
    end

    it 'does not sweep an unrelated later submission by the same email into an earlier payment' do
      registered_by_email = 'buyer@example.com'
      batch_a_id = SecureRandom.uuid
      batch_b_id = SecureRandom.uuid

      pending_ticket.update!(
        attendee_email: 'batch-a@example.com',
        registered_by_email: registered_by_email,
        registration_batch_id: batch_a_id
      )
      create(
        :ticket,
        event: event,
        ticket_type: ticket_type,
        attendee_name: 'Batch A Sibling',
        attendee_email: 'batch-a-sibling@example.com',
        registered_by_email: registered_by_email,
        registration_batch_id: batch_a_id,
        status: :pending_payment,
        payment_status: :pending
      )
      # A second, unrelated submission by the same registrant, same ticket
      # type, made later — must stay untouched by batch A's payment.
      batch_b_ticket = create(
        :ticket,
        event: event,
        ticket_type: ticket_type,
        attendee_name: 'Batch B Buyer',
        attendee_email: 'batch-b@example.com',
        registered_by_email: registered_by_email,
        registration_batch_id: batch_b_id,
        status: :pending_payment,
        payment_status: :pending
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_batch_a_123').and_return(
        { 'id' => 'pay_batch_a_123', 'order_id' => 'order_batch_a_123', 'method' => 'card' }
      )

      record_order(pending_ticket, 'order_batch_a_123', tickets: event.tickets.where(registration_batch_id: batch_a_id))

      post "/v1/public/events/#{event.slug}/payments/callback", params: {
        ticket_public_id: pending_ticket.public_id,
        razorpay_order_id: 'order_batch_a_123',
        razorpay_payment_id: 'pay_batch_a_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:found)
      expect(pending_ticket.reload.payment_status).to eq('paid')
      expect(Ticket.find_by(attendee_email: 'batch-a-sibling@example.com').payment_status).to eq('paid')
      expect(batch_b_ticket.reload.payment_status).to eq('pending')
    end

    it 'pays for the whole batch when the group leader gave no email' do
      batch_id = SecureRandom.uuid
      pending_ticket.update!(attendee_email: nil, registered_by_email: nil, registration_batch_id: batch_id)
      sibling = create(:ticket, event: event, ticket_type: ticket_type, attendee_name: 'Sibling', attendee_email: nil,
                                registration_batch_id: batch_id, status: :pending_payment, payment_status: :pending)
      expected_amount = (ticket_type.current_price.to_f * 2 * 100).round

      expect(gateway_instance).to receive(:create_order).with(hash_including(amount_subunits: expected_amount))
                                                        .and_return('id' => 'order_1', 'amount' => expected_amount)
      allow(gateway_instance).to receive_messages(
        key_id: 'key', valid_signature?: true, fetch_payment: { 'id' => 'pay_1', 'order_id' => 'order_1' }
      )

      post "/v1/public/events/#{event.slug}/payments/create_order", params: { ticket_public_id: pending_ticket.public_id }
      expect(response).to have_http_status(:ok)

      post "/v1/public/events/#{event.slug}/payments/callback", params: {
        ticket_public_id: pending_ticket.public_id, razorpay_order_id: 'order_1',
        razorpay_payment_id: 'pay_1', razorpay_signature: 'valid'
      }
      expect([pending_ticket, sibling].map { |t| t.reload.payment_status }).to all(eq('paid'))
    end

    it 'redirects to the event public registration URL on successful callback' do
      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_sandbox_123').and_return(
        { 'id' => 'pay_sandbox_123', 'order_id' => 'order_sandbox_123', 'method' => 'fpx' }
      )

      record_order(pending_ticket, 'order_sandbox_123')

      post "/v1/public/events/#{event.slug}/payments/callback", params: {
        ticket_public_id: pending_ticket.public_id,
        razorpay_order_id: 'order_sandbox_123',
        razorpay_payment_id: 'pay_sandbox_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:found)
      expect(response.location).to include('https://forms.example.com/register/standard?step=success')
      expect(pending_ticket.reload.ticket_payment.payment_method).to eq('fpx')
    end

    it 'redirects borneo conference-upgrade payments to the conference form path without changing role' do
      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      combined_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Exhibitor & Conference',
        price: 120.0,
        status: :published,
        hidden: false
      )
      conference_form = create(:registration_form, event: borneo_event, name: 'Conference', slug: 'conference')
      conference_form.ticket_types << combined_ticket_type
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        role: 'Custom Exhibitor Role',
        status: :purchased,
        payment_status: :paid
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_upgrade_123').and_return(
        {
          'id' => 'pay_upgrade_123',
          'order_id' => 'order_upgrade_123',
          'method' => 'fpx',
          'notes' => {
            'ticket_public_id' => existing_ticket.public_id,
            'upgrade_target' => 'conference'
          }
        }
      )

      post "/v1/public/events/#{borneo_event.slug}/payments/callback", params: {
        ticket_public_id: existing_ticket.public_id,
        razorpay_order_id: 'order_upgrade_123',
        razorpay_payment_id: 'pay_upgrade_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:found)
      expect(response.location).to include('https://forms.example.com/register/conference?step=success')

      existing_ticket.reload
      expect(existing_ticket.ticket_type).to eq(combined_ticket_type)
      expect(existing_ticket.role).to eq('Custom Exhibitor Role')
    end

    it 'redirects borneo conference-upgrade payments back to the originating conference-like form slug' do
      borneo_event = create(:event, slug: 'borneo-expo-2026', status: :published)
      exhibitor_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Premium Exhibitor Access',
        price: 120.0,
        status: :published,
        hidden: false
      )
      combined_ticket_type = create(
        :ticket_type,
        event: borneo_event,
        name: 'Exhibitor & Conference',
        price: 120.0,
        status: :published,
        hidden: false
      )
      conference_form = create(:registration_form, event: borneo_event, name: 'Conferences', slug: 'conferences')
      conference_form.ticket_types << combined_ticket_type
      existing_ticket = create(
        :ticket,
        event: borneo_event,
        ticket_type: exhibitor_ticket_type,
        attendee_name: 'Existing Exhibitor',
        attendee_email: 'exhibitor@example.com',
        role: 'Premium Exhibitor Access',
        status: :purchased,
        payment_status: :paid
      )

      allow(gateway_instance).to receive(:valid_signature?).and_return(true)
      allow(gateway_instance).to receive(:fetch_payment).with('pay_upgrade_slug_123').and_return(
        {
          'id' => 'pay_upgrade_slug_123',
          'order_id' => 'order_upgrade_slug_123',
          'method' => 'fpx',
          'notes' => {
            'ticket_public_id' => existing_ticket.public_id,
            'upgrade_target' => 'conference',
            'form_slug' => 'conferences'
          }
        }
      )

      post "/v1/public/events/#{borneo_event.slug}/payments/callback", params: {
        ticket_public_id: existing_ticket.public_id,
        razorpay_order_id: 'order_upgrade_slug_123',
        razorpay_payment_id: 'pay_upgrade_slug_123',
        razorpay_signature: 'valid_signature'
      }

      expect(response).to have_http_status(:found)
      expect(response.location).to include('https://forms.example.com/register/conferences?step=success')
    end
  end

  describe 'POST /v1/public/payments/webhook' do
    let(:captured_payload) do
      {
        event: 'payment.captured',
        payload: {
          payment: {
            entity: {
              id: 'pay_webhook_123',
              order_id: 'order_webhook_123',
              method: 'upi',
              notes: {
                ticket_public_id: pending_ticket.public_id
              }
            }
          }
        }
      }
    end

    it 'marks ticket paid when webhook signature is valid' do
      allow(gateway_instance).to receive(:valid_webhook_signature?).and_return(true)

      record_order(pending_ticket, 'order_webhook_123')

      post '/v1/public/payments/webhook', params: captured_payload.to_json, headers: {
        'CONTENT_TYPE' => 'application/json',
        'X-Razorpay-Signature' => 'valid_webhook_signature'
      }

      expect(response).to have_http_status(:ok)
      pending_ticket.reload
      expect(pending_ticket.payment_status).to eq('paid')
      expect(pending_ticket.status).to eq('purchased')
      expect(pending_ticket.ticket_payment.payment_method).to eq('upi')
    end

    it 'rejects invalid webhook signature' do
      allow(gateway_instance).to receive(:valid_webhook_signature?).and_return(false)

      post '/v1/public/payments/webhook', params: captured_payload.to_json, headers: {
        'CONTENT_TYPE' => 'application/json',
        'X-Razorpay-Signature' => 'invalid_webhook_signature'
      }

      expect(response).to have_http_status(:unprocessable_content)
      pending_ticket.reload
      expect(pending_ticket.payment_status).to eq('pending')
      expect(pending_ticket.status).to eq('pending_payment')
    end

    it 'marks exhibitor registration payment as paid for exhibitor webhook notes' do
      vendor = create(:user, :vendor, email: 'exhibitor@example.com')
      exhibitor = create(:exhibitor, :with_exhibitor_kit, event: event, vendor: vendor)
      booth_price = create(:exhibitor_booth_price, event: event, booth_type: 'shell_scheme', label: 'Malaysian',
                                                   price: 1500)
      exhibitor_kit = exhibitor.exhibitor_kit
      exhibitor_kit.update!(
        exhibitor_booth_price: booth_price,
        amount_paid: 1500,
        payment_status: :unpaid
      )

      payload = {
        event: 'payment.captured',
        payload: {
          payment: {
            entity: {
              id: 'pay_exhibitor_webhook_123',
              order_id: 'order_exhibitor_webhook_123',
              method: 'card',
              notes: {
                type: 'exhibitor_registration',
                exhibitor_kit_id: exhibitor_kit.id
              }
            }
          }
        }
      }

      allow(gateway_instance).to receive(:valid_webhook_signature?).and_return(true)

      post '/v1/public/payments/webhook', params: payload.to_json, headers: {
        'CONTENT_TYPE' => 'application/json',
        'X-Razorpay-Signature' => 'valid_webhook_signature'
      }

      expect(response).to have_http_status(:ok)
      exhibitor_kit.reload
      payment = exhibitor_kit.exhibitor_registration_payment

      expect(exhibitor_kit.payment_status).to eq('paid')
      expect(payment).to be_present
      expect(payment.status).to eq('paid')
      expect(payment.gateway_payment_id).to eq('pay_exhibitor_webhook_123')
      expect(payment.payment_method).to eq('card')
    end

    it 'uses the event-specific gateway when exhibitor webhook notes include event_slug' do
      gateway_event = create(:event, status: :published)
      vendor = create(:user, :vendor, email: 'event-gateway@example.com')
      exhibitor = create(:exhibitor, :with_exhibitor_kit, event: gateway_event, vendor: vendor)
      booth_price = create(:exhibitor_booth_price, event: gateway_event, booth_type: 'shell_scheme',
                                                   label: 'Premium', price: 1800)
      exhibitor_kit = exhibitor.exhibitor_kit
      exhibitor_kit.update!(
        exhibitor_booth_price: booth_price,
        amount_paid: 1800,
        payment_status: :unpaid
      )

      payload = {
        event: 'payment.captured',
        payload: {
          payment: {
            entity: {
              id: 'pay_exhibitor_gateway_123',
              order_id: 'order_exhibitor_gateway_123',
              method: 'card',
              notes: {
                type: 'exhibitor_registration',
                event_slug: gateway_event.slug,
                exhibitor_kit_id: exhibitor_kit.id
              }
            }
          }
        }
      }

      allow(Payments::RazorpayGateway).to receive(:for_event).with(gateway_event).and_return(gateway_instance)
      allow(gateway_instance).to receive(:valid_webhook_signature?).and_return(true)

      post '/v1/public/payments/webhook', params: payload.to_json, headers: {
        'CONTENT_TYPE' => 'application/json',
        'X-Razorpay-Signature' => 'valid_webhook_signature'
      }

      expect(response).to have_http_status(:ok)
      expect(Payments::RazorpayGateway).to have_received(:for_event).with(gateway_event)
      exhibitor_kit.reload
      expect(exhibitor_kit.payment_status).to eq('paid')
    end

    it 'returns ok and keeps exhibitor registration paid when payment.captured is replayed' do
      vendor = create(:user, :vendor, email: 'replay@example.com')
      exhibitor = create(:exhibitor, :with_exhibitor_kit, event: event, vendor: vendor)
      booth_price = create(:exhibitor_booth_price, event: event, booth_type: 'shell_scheme', label: 'Replay',
                                                   price: 2000)
      exhibitor_kit = exhibitor.exhibitor_kit
      exhibitor_kit.update!(
        exhibitor_booth_price: booth_price,
        amount_paid: 2000,
        payment_status: :paid
      )
      exhibitor_kit.create_exhibitor_registration_payment!(
        gateway: 'razorpay',
        amount: 2000,
        status: :paid,
        gateway_payment_id: 'pay_exhibitor_replay_123',
        payment_method: 'card',
        gateway_response: {
          'id' => 'pay_exhibitor_replay_123',
          'order_id' => 'order_exhibitor_replay_123',
          'method' => 'card'
        }
      )

      payload = {
        event: 'payment.captured',
        payload: {
          payment: {
            entity: {
              id: 'pay_exhibitor_replay_123',
              order_id: 'order_exhibitor_replay_123',
              method: 'card',
              notes: {
                type: 'exhibitor_registration',
                exhibitor_kit_id: exhibitor_kit.id
              }
            }
          }
        }
      }

      allow(gateway_instance).to receive(:valid_webhook_signature?).and_return(true)

      post '/v1/public/payments/webhook', params: payload.to_json, headers: {
        'CONTENT_TYPE' => 'application/json',
        'X-Razorpay-Signature' => 'valid_webhook_signature'
      }

      expect(response).to have_http_status(:ok)
      exhibitor_kit.reload
      expect(exhibitor_kit.payment_status).to eq('paid')
      expect(exhibitor_kit.exhibitor_registration_payment.status).to eq('paid')
    end

    context 'extra_team_member payment type' do
      let(:extra_team_member_event) { create(:event, status: :published, use_exhibitor_kit: true) }
      let(:vendor) { create(:user, :vendor) }
      let(:exhibitor) do
        create(:exhibitor, :with_exhibitor_kit, event: extra_team_member_event, vendor: vendor)
      end
      let(:kit) { exhibitor.exhibitor_kit }
      let!(:payment) do
        kit.exhibitor_team_member_payments.create!(
          extra_member_count: 1,
          fee_per_member: 50.0,
          amount: 50.0,
          status: :pending,
          payment_source: :payment_gateway,
          gateway: 'razorpay',
          gateway_response: { 'id' => 'order_extra_webhook_123', 'amount' => 5000 }
        )
      end

      before do
        EventPaymentGateway.create!(
          event: extra_team_member_event,
          provider: 'razorpay',
          key_id: 'rzp_extra_key',
          key_secret: 'secret',
          webhook_secret: 'webhook_secret'
        )
      end

      it 'marks extra team member payment as verified on payment.captured webhook' do
        allow(gateway_instance).to receive(:valid_webhook_signature?).and_return(true)

        payload = {
          event: 'payment.captured',
          payload: {
            payment: {
              entity: {
                id: 'pay_webhook_extra_123',
                order_id: 'order_extra_webhook_123',
                method: 'card',
                notes: {
                  type: 'extra_team_member',
                  event_slug: extra_team_member_event.slug,
                  payment_id: payment.id.to_s
                }
              }
            }
          }
        }

        post '/v1/public/payments/webhook', params: payload.to_json, headers: {
          'CONTENT_TYPE' => 'application/json',
          'X-Razorpay-Signature' => 'valid_sig'
        }

        expect(response).to have_http_status(:ok)
        payment.reload
        expect(payment.status).to eq('verified')
        expect(payment.gateway_payment_id).to eq('pay_webhook_extra_123')
        expect(payment.payment_method).to eq('card')
        expect(payment.paid_at).to be_present
      end

      it 'marks extra team member payment as rejected on payment.failed webhook' do
        allow(gateway_instance).to receive(:valid_webhook_signature?).and_return(true)

        payload = {
          event: 'payment.failed',
          payload: {
            payment: {
              entity: {
                id: 'pay_webhook_extra_fail',
                order_id: 'order_extra_webhook_123',
                notes: {
                  type: 'extra_team_member',
                  event_slug: extra_team_member_event.slug,
                  payment_id: payment.id.to_s
                }
              }
            }
          }
        }

        post '/v1/public/payments/webhook', params: payload.to_json, headers: {
          'CONTENT_TYPE' => 'application/json',
          'X-Razorpay-Signature' => 'valid_sig'
        }

        expect(response).to have_http_status(:ok)
        payment.reload
        expect(payment.status).to eq('rejected')
      end
    end
  end
end
