require "test_helper"

class ImportsControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    sign_in @user = users(:family_admin)
    ensure_tailwind_build
  end

  test "gets index" do
    get imports_url

    assert_response :success

    @user.family.imports.ordered.each do |import|
      assert_select "#" + dom_id(import), count: 1
    end
  end

  # DS::Button with an href renders button_to, which POSTs unless given a
  # method. revert only routes PUT, so Try again hit a routing error.
  test "try again on a failed revert PUTs to revert" do
    import = imports(:transaction)
    import.update_columns(status: "revert_failed")
    TransactionImport.any_instance.stubs(uploaded?: true, publishable?: true)

    get import_url(import)

    assert_response :success
    assert_select "form[action=?]", revert_import_path(import) do
      assert_select "input[name=_method][value=put]"
    end
  end

  # POSTing to imports_path is create, which needs import params.
  test "back to imports on an empty import is a link to the imports page" do
    import = imports(:transaction)
    TransactionImport.any_instance.stubs(uploaded?: true, publishable?: true)

    get import_url(import)

    assert_response :success
    assert_select "a[href=?]", imports_path, text: I18n.t("imports.ready.back_to_imports")
    assert_select "form[action=?]", imports_path, count: 0
  end

  test "cancel marks a lost import as failed" do
    import = imports(:transaction)
    import.update_columns(status: "importing", updated_at: 2.hours.ago)

    post cancel_import_path(import)

    assert_redirected_to imports_path
    assert_equal "failed", import.reload.status
    assert_equal Import.lost_error_message, import.error
  end

  test "cancel refuses an import that is not presumed lost" do
    import = imports(:transaction)
    import.update_columns(status: "importing", updated_at: 5.minutes.ago)

    post cancel_import_path(import)

    assert_equal I18n.t("imports.cancel.not_cancellable"), flash[:alert]
    assert_equal "importing", import.reload.status
  end

  test "cannot cancel another family's import" do
    import = imports(:transaction)
    import.update_columns(status: "importing", updated_at: 2.hours.ago)

    sign_in users(:empty)

    post cancel_import_path(import)

    assert_response :not_found
    assert_equal "importing", import.reload.status
  end

  test "shows disabled account-dependent imports when family has no accounts" do
    sign_in users(:empty)

    get new_import_url

    assert_response :success
    assert_select "button", text: "Import accounts"
    assert_select "button", text: "Import transactions", count: 0
    assert_select "button", text: "Import investments", count: 0
    assert_select "button", text: "Import from Mint", count: 1
    assert_select "button", text: "Import from Actual Budget", count: 1
    assert_select "button", text: "Import from Quicken (QIF)", count: 1
    assert_select "button", text: "Import from YNAB", count: 1
    assert_select "span", text: "Import accounts first to unlock this option.", count: 2
    assert_select "div[aria-disabled=true]", count: 2
  end

  test "creates import" do
    assert_difference "Import.count", 1 do
      post imports_url, params: {
        import: {
          type: "TransactionImport"
        }
      }
    end

    assert_redirected_to import_upload_url(Import.all.ordered.first)
  end

  test "dropping a Sure transactions.csv export presets the export sign convention" do
    exported_csv = "#{Family::DataExporter::TRANSACTIONS_CSV_HEADERS.join(",")}\n2024-05-15,Checking Account,42.5,Grocery,,,,USD\n"

    post imports_url, params: {
      import: {
        type: "TransactionImport",
        import_file: Rack::Test::UploadedFile.new(StringIO.new(exported_csv), "text/csv", original_filename: "transactions.csv")
      }
    }

    import = Import.all.ordered.first
    assert_redirected_to import_configuration_url(import)
    assert_equal "inflows_negative", import.signage_convention
    assert_equal "%Y-%m-%d", import.date_format
  end

  test "dropping a CSV with non-ASCII characters presets by header and does not fail" do
    header = Family::DataExporter::TRANSACTIONS_CSV_HEADERS.join(",")
    [ "#{header}\n2024-05-15,Checking Account,42.5,Café,,,,USD\n", "\uFEFFdate,amount,name\n2024-05-15,5,Café\n" ].each do |csv|
      file = Tempfile.new([ "upload", ".csv" ], binmode: true)
      file.write(csv)
      file.rewind

      assert_difference "Import.count", 1 do
        post imports_url, params: {
          import: { type: "TransactionImport", import_file: Rack::Test::UploadedFile.new(file.path, "text/csv") }
        }
      end

      import = Import.all.ordered.first
      assert_redirected_to import_configuration_url(import)
      assert_equal csv.start_with?(header) ? "inflows_negative" : "inflows_positive", import.signage_convention
    ensure
      file&.close!
    end
  end

  test "create with an empty request body redirects back with an alert" do
    assert_no_difference "Import.count" do
      post imports_url
    end

    assert_redirected_to new_import_url
    assert_equal I18n.t("imports.create.missing_upload"), flash[:alert]
  end

  test "create with SureImport type but no file redirects back with an alert" do
    assert_no_difference "Import.count" do
      post imports_url, params: { import: { type: "SureImport" } }
    end

    assert_redirected_to new_import_url
    assert_equal I18n.t("imports.create.missing_upload"), flash[:alert]
  end

  test "publishes import" do
    import = imports(:transaction)

    TransactionImport.any_instance.expects(:publish_later).once

    post publish_import_url(import)

    assert_equal "Your import has started in the background.", flash[:notice]
    assert_redirected_to import_path(import)
  end

  test "a lost publish race is reported without starting a second publish" do
    import = imports(:transaction)
    TransactionImport.any_instance.expects(:publish_later).raises(Import::AlreadyClaimedError)

    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("imports.publish.already_claimed"), flash[:alert]
  end

  test "publishing an import another request already completed is refused" do
    import = imports(:transaction)
    import.update_columns(status: "complete")

    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("imports.publish.already_claimed"), flash[:alert]
  end

  test "a publish that could not be queued is reported as not published" do
    import = imports(:transaction)
    TransactionImport.any_instance.stubs(:publish_later).raises(Import::EnqueueFailedError)

    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("imports.publish.enqueue_failed"), flash[:alert]
  end

  test "a blank row date sends the user back to the clean step with a correction" do
    import = imports(:transaction)
    message = I18n.t("imports.errors.blank_dates")
    TransactionImport.any_instance.stubs(:publish_later).raises(Import::InvalidRowDataError, message)

    post publish_import_url(import)

    assert_redirected_to import_clean_path(import, view: "errors")
    assert_equal message, flash[:alert]
  end

  test "member cannot publish import targeting a read only shared account" do
    import = imports(:transaction)
    import.update!(account: accounts(:credit_card))
    TransactionImport.any_instance.expects(:publish_later).never

    sign_in users(:family_member)
    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("accounts.not_authorized"), flash[:alert]
  end

  test "member cannot publish import with account mapping to an unshared account" do
    import = imports(:transaction)
    import.mappings.create!(type: "Import::AccountMapping", key: "Brokerage", mappable: accounts(:investment))
    TransactionImport.any_instance.expects(:publish_later).never

    sign_in users(:family_member)
    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("accounts.not_authorized"), flash[:alert]
  end

  test "member can publish import targeting a full control shared account" do
    import = imports(:transaction)
    import.update!(account: accounts(:depository))
    import.mappings.create!(type: "Import::AccountMapping", key: "Checking", mappable: accounts(:depository))
    TransactionImport.any_instance.expects(:publish_later).once

    sign_in users(:family_member)
    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("imports.publish.started"), flash[:notice]
  end

  test "member cannot revert import whose entries are in a read only shared account" do
    import = imports(:transaction)
    import.update!(status: :complete)
    entries(:transaction).update!(import: import, account: accounts(:credit_card))
    TransactionImport.any_instance.expects(:revert_later).never

    sign_in users(:family_member)
    put revert_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("accounts.not_authorized"), flash[:alert]
  end

  test "member cannot delete import whose entries are in a read only shared account" do
    import = imports(:transaction)
    import.update!(status: :failed)
    entries(:transaction).update!(import: import, account: accounts(:credit_card))

    sign_in users(:family_member)
    assert_no_difference([ "Import.count", "Entry.count" ]) do
      delete import_url(import)
    end

    assert_redirected_to import_path(import)
    assert_equal I18n.t("accounts.not_authorized"), flash[:alert]
  end

  test "member cannot publish QIF import whose embedded account matches a read only shared account" do
    import = qif_import_with_embedded_account(accounts(:credit_card).name)
    QifImport.any_instance.expects(:publish_later).never

    sign_in users(:family_member)
    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("accounts.not_authorized"), flash[:alert]
  end

  test "member can publish QIF import whose embedded account is new" do
    import = qif_import_with_embedded_account("Brand New QIF Account")
    QifImport.any_instance.expects(:publish_later).once

    sign_in users(:family_member)
    post publish_import_url(import)

    assert_redirected_to import_path(import)
    assert_equal I18n.t("imports.publish.started"), flash[:notice]
  end

  test "destroys import" do
    import = imports(:transaction)

    assert_difference "Import.count", -1 do
      delete import_url(import)
    end

    assert_redirected_to imports_path
  end

  test "respects SURE_IMPORT_MAX_NDJSON_SIZE_MB when creating Sure import (#3010)" do
    configured_limit = 2.megabytes
    SureImport.stubs(:max_ndjson_size).returns(configured_limit)

    oversized_file = Rack::Test::UploadedFile.new(
      StringIO.new("x" * (configured_limit + 1)),
      "application/x-ndjson",
      original_filename: "all.ndjson"
    )

    assert_no_difference "Import.count" do
      post imports_url, params: {
        import: {
          type: "SureImport",
          import_file: oversized_file
        }
      }
    end

    assert_redirected_to new_import_url
    assert_equal I18n.t("imports.create.file_too_large", max_size: configured_limit / 1.megabyte), flash[:alert]
  end

  test "shows a friendly warning when a Sure import's transactions reference merchants missing from the export (#3113)" do
    import = @user.family.imports.create!(type: "SureImport")
    ndjson = [
      { type: "Account", data: {
        id: "account-1", name: "Old Export Checking", balance: "1000.00", currency: "USD",
        accountable_type: "Depository", accountable: { subtype: "checking" }
      } },
      { type: "Transaction", data: {
        id: "transaction-1", account_id: "account-1", merchant_id: "merchant-never-exported",
        date: "2024-01-15", amount: "42.50", name: "Amazon purchase", currency: "USD"
      } }
    ].map(&:to_json).join("\n")
    import.ndjson_file.attach(io: StringIO.new(ndjson), filename: "all.ndjson", content_type: "application/x-ndjson")
    import.sync_ndjson_rows_count!

    get import_url(import)

    assert_response :success
    assert_includes response.body, I18n.t("imports.ready.missing_merchant_warning_title")
  end

  test "does not show the missing merchant warning for a Sure import with no unresolved merchant references" do
    import = @user.family.imports.create!(type: "SureImport")
    ndjson = [
      { type: "Account", data: {
        id: "account-1", name: "Clean Export Checking", balance: "1000.00", currency: "USD",
        accountable_type: "Depository", accountable: { subtype: "checking" }
      } }
    ].map(&:to_json).join("\n")
    import.ndjson_file.attach(io: StringIO.new(ndjson), filename: "all.ndjson", content_type: "application/x-ndjson")
    import.sync_ndjson_rows_count!

    get import_url(import)

    assert_response :success
    assert_not_includes response.body, I18n.t("imports.ready.missing_merchant_warning_title")
  end

  test "explains that unnamed recurring transactions with a missing merchant will be skipped" do
    import = @user.family.imports.create!(type: "SureImport")
    ndjson = [
      { type: "Account", data: {
        id: "account-1", name: "Checking", balance: "1000.00", currency: "USD",
        accountable_type: "Depository", accountable: { subtype: "checking" }
      } },
      { type: "RecurringTransaction", data: {
        id: "recurring-1", account_id: "account-1", merchant_id: "merchant-never-exported",
        amount: "11.99", currency: "USD", expected_day_of_month: 28,
        last_occurrence_date: "2026-08-28", next_expected_date: "2026-09-28"
      } }
    ].map(&:to_json).join("\n")
    import.ndjson_file.attach(io: StringIO.new(ndjson), filename: "all.ndjson", content_type: "application/x-ndjson")
    import.sync_ndjson_rows_count!

    get import_url(import)

    assert_response :success
    assert_includes response.body, I18n.t("imports.ready.missing_merchant_warning_title")
    assert_includes response.body, I18n.t("imports.ready.skipped_recurring_description", count: 1).squish
    assert_not_includes response.body, "merchant reference in this file"
  end

  test "shows a friendly notice when a Sure import reuses existing categories, tags or merchants by name (#3113)" do
    @user.family.categories.create!(name: "Groceries", color: "#407706", lucide_icon: "shopping-basket")
    import = @user.family.imports.create!(type: "SureImport")
    ndjson = [
      { type: "Category", data: { id: "category-1", name: "Groceries" } }
    ].map(&:to_json).join("\n")
    import.ndjson_file.attach(io: StringIO.new(ndjson), filename: "all.ndjson", content_type: "application/x-ndjson")
    import.sync_ndjson_rows_count!

    get import_url(import)

    assert_response :success
    assert_includes response.body, I18n.t("imports.ready.reused_taxonomy_notice_title")
  end

  test "does not show the reused taxonomy notice for a Sure import with no name collisions" do
    import = @user.family.imports.create!(type: "SureImport")
    ndjson = [
      { type: "Category", data: { id: "category-1", name: "A Brand New Category Name" } }
    ].map(&:to_json).join("\n")
    import.ndjson_file.attach(io: StringIO.new(ndjson), filename: "all.ndjson", content_type: "application/x-ndjson")
    import.sync_ndjson_rows_count!

    get import_url(import)

    assert_response :success
    assert_not_includes response.body, I18n.t("imports.ready.reused_taxonomy_notice_title")
  end

  test "shows the differences when an existing provider merchant differs from the Sure import file" do
    ProviderMerchant.create!(name: "AMZN MKTP", source: "plaid", website_url: "https://amazon.com")
    import = @user.family.imports.create!(type: "SureImport")
    ndjson = [
      { type: "Account", data: {
        id: "account-1", name: "Checking", balance: "1000.00", currency: "USD",
        accountable_type: "Depository", accountable: { subtype: "checking" }
      } },
      { type: "ProviderMerchant", data: { id: "pm-1", name: "AMZN MKTP", source: "plaid", website_url: "https://amazon.co.uk" } }
    ].map(&:to_json).join("\n")
    import.ndjson_file.attach(io: StringIO.new(ndjson), filename: "all.ndjson", content_type: "application/x-ndjson")
    import.sync_ndjson_rows_count!

    get import_url(import)

    assert_response :success
    assert_includes response.body, I18n.t("imports.ready.provider_merchant_diff_title")
    assert_includes response.body, "AMZN MKTP"
    assert_includes response.body, "keeping https://amazon.com, file has https://amazon.co.uk"
  end

  test "does not show the provider merchant differences notice without a difference" do
    import = @user.family.imports.create!(type: "SureImport")
    ndjson = [
      { type: "Account", data: {
        id: "account-1", name: "Checking", balance: "1000.00", currency: "USD",
        accountable_type: "Depository", accountable: { subtype: "checking" }
      } }
    ].map(&:to_json).join("\n")
    import.ndjson_file.attach(io: StringIO.new(ndjson), filename: "all.ndjson", content_type: "application/x-ndjson")
    import.sync_ndjson_rows_count!

    get import_url(import)

    assert_response :success
    assert_not_includes response.body, I18n.t("imports.ready.provider_merchant_diff_title")
  end

  test "import ready notices use singular and plural wording" do
    {
      "imports.ready.missing_merchant_warning_description" => [ "1 merchant reference in this file", "2 merchant references in this file" ],
      "imports.ready.reused_taxonomy_notice_description" => [ "1 category, tag or merchant", "2 categories, tags or merchants" ],
      "imports.ready.provider_merchant_diff_description" => [ "1 merchant in this file", "2 merchants in this file" ]
    }.each do |key, (singular, plural)|
      assert_includes I18n.t(key, count: 1), singular
      assert_includes I18n.t(key, count: 2), plural
    end
  end

  private
    def qif_import_with_embedded_account(name)
      import = QifImport.create!(family: families(:dylan_family))
      import.update!(raw_file_str: <<~QIF)
        !Account
        N#{name}
        TBank
        ^
        !Type:Bank
        D1/ 1'24
        U-25.00
        T-25.00
        PCoffee Shop
        ^
      QIF
      import.generate_rows_from_csv
      import.reload
    end
end
