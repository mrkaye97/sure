class RemoveLocaleFromUsersAndFamilies < ActiveRecord::Migration[8.1]
  def change
    remove_index :users, :locale
    remove_column :users, :locale, :string
    remove_column :families, :locale, :string, default: "en"
  end
end
