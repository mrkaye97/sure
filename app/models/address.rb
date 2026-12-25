class Address < ApplicationRecord
  belongs_to :addressable, polymorphic: true

  def to_s
    string = "#{line1} #{line2}, #{locality}, #{region} #{postal_code} #{country}"

    # Clean up the string to maintain comma formatting
    string.split(",").map(&:strip).reject(&:empty?).join(", ")
  end
end
