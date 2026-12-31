class RsvpSettingPolicy < ApplicationPolicy
  %i[show? update? secret?].each do |action|
    define_method(action) { user.present? && user.is_org_owner? }
  end
end
