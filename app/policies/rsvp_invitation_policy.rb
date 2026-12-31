# Event admins may see who is coming. Only org owners add people and send, the
# same rule as email blasts, so event staff can't mass-message.
class RsvpInvitationPolicy < ApplicationPolicy
  %i[index? export?].each do |action|
    define_method(action) { user.present? && (user.is_org_owner? || user.is_event_admin?(record.event)) }
  end

  %i[create? update? destroy? deliver?].each do |action|
    define_method(action) { user.present? && user.is_org_owner? }
  end
end
