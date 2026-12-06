class CreateMcpLoginActivities < ActiveRecord::Migration[8.1]
  def change
    create_table :mcp_login_activities do |t|
      t.string  :strategy, null: false
      t.boolean :success, null: false
      t.string  :failure_reason
      t.string  :identity_digest
      t.references :user, foreign_key: { on_delete: :cascade }
      t.string  :context
      t.string  :ip
      t.text    :user_agent
      t.datetime :created_at, null: false
    end

    add_index :mcp_login_activities, :created_at
    add_index :mcp_login_activities, [ :identity_digest, :created_at ]
    add_index :mcp_login_activities, [ :ip, :created_at ]
  end
end
