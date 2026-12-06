# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_06_100000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "accounts", force: :cascade do |t|
    t.string "name", null: false
    t.datetime "onboarded_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "groundwork_account_id"
    t.index ["groundwork_account_id"], name: "index_accounts_on_groundwork_account_id", unique: true
  end

  create_table "connections", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "type", null: false
    t.string "name", null: false
    t.string "external_id", null: false
    t.text "access_token"
    t.text "refresh_token"
    t.datetime "token_expires_at"
    t.boolean "token_active", default: true, null: false
    t.datetime "token_refresh_failed_at"
    t.string "token_refresh_error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "external_id"], name: "index_connections_on_user_id_and_external_id", unique: true
    t.index ["user_id", "type"], name: "index_connections_on_user_id_and_type"
    t.index ["user_id"], name: "index_connections_on_user_id"
  end

  create_table "mcp_login_activities", force: :cascade do |t|
    t.string "strategy", null: false
    t.boolean "success", null: false
    t.string "failure_reason"
    t.string "identity_digest"
    t.bigint "user_id"
    t.string "context"
    t.string "ip"
    t.text "user_agent"
    t.datetime "created_at", null: false
    t.index ["created_at"], name: "index_mcp_login_activities_on_created_at"
    t.index ["identity_digest", "created_at"], name: "index_mcp_login_activities_on_identity_digest_and_created_at"
    t.index ["ip", "created_at"], name: "index_mcp_login_activities_on_ip_and_created_at"
    t.index ["user_id"], name: "index_mcp_login_activities_on_user_id"
  end

  create_table "mcp_tool_calls", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "account_id"
    t.string "tool_name", null: false
    t.boolean "read_only", default: false, null: false
    t.string "outcome", null: false
    t.string "error_class"
    t.integer "duration_ms"
    t.string "client_name"
    t.datetime "created_at", null: false
    t.index ["account_id"], name: "index_mcp_tool_calls_on_account_id"
    t.index ["created_at"], name: "index_mcp_tool_calls_on_created_at"
    t.index ["user_id", "created_at"], name: "index_mcp_tool_calls_on_user_id_and_created_at"
    t.index ["user_id"], name: "index_mcp_tool_calls_on_user_id"
  end

  create_table "oauth_access_grants", force: :cascade do |t|
    t.bigint "resource_owner_id", null: false
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "code_challenge"
    t.string "code_challenge_method"
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", force: :cascade do |t|
    t.bigint "resource_owner_id"
    t.bigint "application_id", null: false
    t.string "token", null: false
    t.string "refresh_token"
    t.integer "expires_in"
    t.string "scopes"
    t.datetime "created_at", null: false
    t.datetime "revoked_at"
    t.string "previous_refresh_token", default: "", null: false
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", force: :cascade do |t|
    t.string "name", null: false
    t.string "uid", null: false
    t.string "secret"
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.boolean "confidential", default: true, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "users", force: :cascade do |t|
    t.bigint "account_id", null: false
    t.string "email", null: false
    t.string "name"
    t.string "identity_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "role", default: "member", null: false
    t.index ["account_id"], name: "index_users_on_account_id"
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["identity_id"], name: "index_users_on_identity_id", unique: true
  end

  add_foreign_key "connections", "users"
  add_foreign_key "mcp_login_activities", "users", on_delete: :cascade
  add_foreign_key "mcp_tool_calls", "accounts", on_delete: :nullify
  add_foreign_key "mcp_tool_calls", "users", on_delete: :cascade
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id"
  add_foreign_key "users", "accounts"
end
