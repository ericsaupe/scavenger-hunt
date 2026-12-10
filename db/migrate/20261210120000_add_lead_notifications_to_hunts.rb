# frozen_string_literal: true

class AddLeadNotificationsToHunts < ActiveRecord::Migration[8.1]
  def change
    add_column :hunts, :lead_notifications, :boolean, default: false, null: false
  end
end
