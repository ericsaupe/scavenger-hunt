# frozen_string_literal: true

class AddSpotlightMessageToHunts < ActiveRecord::Migration[8.1]
  def change
    add_reference :hunts, :spotlight_message, foreign_key: {to_table: :messages, on_delete: :nullify}, null: true
  end
end
