require 'rails_helper'

RSpec.describe RsvpInvitationPolicy, type: :policy do
  let(:event) { create(:event, use_rsvp: true) }
  let(:invitation) { create(:rsvp_invitation, event: event) }
  let(:owner) { create(:user, :org_owner) }
  let(:admin) { create(:user, :member).tap { |u| create(:event_assignment, role: :event_admin, event: event, user: u) } }
  let(:team) { create(:user, :member).tap { |u| create(:event_assignment, role: :event_team_member, event: event, user: u) } }
  let(:writes) { %i[create update destroy deliver] }

  it { expect(described_class.new(owner, invitation)).to permit_actions(%i[index export] + writes) }
  it { expect(described_class.new(admin, invitation)).to permit_actions(%i[index export]) }
  it { expect(described_class.new(admin, invitation)).to forbid_actions(writes) }
  it { expect(described_class.new(team, invitation)).to forbid_actions(%i[index export] + writes) }

  it 'keeps settings and the secret to org owners' do
    setting = RsvpSetting.new(event: event)
    expect(RsvpSettingPolicy.new(owner, setting)).to permit_actions(%i[show update secret])
    expect(RsvpSettingPolicy.new(admin, setting)).to forbid_actions(%i[show update secret])
  end
end
