# The shape of data expected by `confirm_dialog_controller.js` to override the
# default browser confirm API via Turbo. The dialog renders every field as text,
# so record names can be interpolated as they are.
class CustomConfirm
  class << self
    # For a record's own name (an email, a tag, a connection): shown exactly as
    # stored.
    def for_resource_deletion(resource_name, high_severity: false)
      deletion(resource_name, resource_name, high_severity:)
    end

    # For a fixed English noun such as "rule": title case in the heading and
    # button, lower case in the body.
    def for_noun_deletion(noun, high_severity: false)
      deletion(noun.titleize, noun.downcase, high_severity:)
    end

    private
      def deletion(heading_name, body_name, high_severity:)
        new(
          destructive: true,
          high_severity: high_severity,
          title: "Delete #{heading_name}?",
          body: "Are you sure you want to delete #{body_name}? This is not reversible.",
          btn_text: "Delete #{heading_name}"
        )
      end
  end

  def initialize(title: default_title, body: default_body, btn_text: default_btn_text, destructive: false, high_severity: false)
    @title = title
    @body = body
    @btn_text = btn_text
    @btn_variant = derive_btn_variant(destructive, high_severity)
  end

  def to_data_attribute
    {
      title: title,
      body: body,
      confirmText: btn_text,
      variant: btn_variant
    }
  end

  private
    attr_reader :title, :body, :btn_text, :btn_variant

    def derive_btn_variant(destructive, high_severity)
      return "primary" unless destructive
      high_severity ? "destructive" : "outline-destructive"
    end

    def default_title
      "Are you sure?"
    end

    def default_body
      "This is not reversible."
    end

    def default_btn_text
      "Confirm"
    end
end
