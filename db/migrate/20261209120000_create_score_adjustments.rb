# frozen_string_literal: true

class CreateScoreAdjustments < ActiveRecord::Migration[8.1]
  def change
    create_table :score_adjustments do |t|
      t.references :team, null: false, foreign_key: {on_delete: :cascade}
      t.integer :points, null: false
      t.string :reason
      t.timestamps
    end
  end
end
