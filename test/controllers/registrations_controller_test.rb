require "test_helper"

class RegistrationsControllerTest < ActionDispatch::IntegrationTest
  test "new" do
    get new_registration_url
    assert_response :success
  end

  test "create redirects to correct URL" do
    post registration_url, params: { user: {
      email: "john@example.com",
      password: "Password1!" } }

    assert_redirected_to root_url
  end

  test "create ignores a name param" do
    assert_difference "User.count", +1 do
      post registration_url, params: { user: {
        name: "John",
        email: "named@example.com",
        password: "Password1!" } }
    end

    assert_redirected_to root_url
  end

  # Signing up is a privilege change like signing in, and goes through the
  # same create_session_for, so the pre-auth session must not survive it.
  test "create discards pre-auth session state" do
    get new_registration_url(return_to: "/transactions")
    assert_equal "/transactions", session[:return_to], "the sentinel must really be in the pre-auth session"

    post registration_url, params: { user: {
      email: "rotation@example.com",
      password: "Password1!" } }

    assert_redirected_to root_url
    assert_nil session[:return_to]
  end

  test "create rolls back registration when session creation fails" do
    RegistrationsController.any_instance.stubs(:create_session_for).returns(false)

    assert_no_difference "User.count" do
      post registration_url, params: { user: {
        email: "session-failure@example.com",
        password: "Password1!" } }
    end

    assert_response :unprocessable_entity
    assert_nil User.find_by(email: "session-failure@example.com")
  end

  test "first user of instance becomes super_admin" do
    # Clear all users to simulate fresh instance
    User.connection.disable_referential_integrity { User.delete_all }

    assert_difference "User.count", +1 do
      post registration_url, params: { user: {
        email: "firstuser@example.com",
        password: "Password1!" } }
    end

    first_user = User.find_by(email: "firstuser@example.com")
    assert first_user.super_admin?, "First user should be super_admin"
  end

  test "subsequent users become admin not super_admin" do
    # Ensure users exist from fixtures
    assert User.exists?

    assert_difference "User.count", +1 do
      post registration_url, params: { user: {
        email: "seconduser@example.com",
        password: "Password1!" } }
    end

    new_user = User.find_by(email: "seconduser@example.com")
    assert new_user.admin?, "Subsequent user should be admin"
    assert_not new_user.super_admin?, "Subsequent user should not be super_admin"
  end

  test "sign-up names each broken password rule" do
    assert_no_difference "User.count" do
      post registration_url, params: { user: { email: "weakpassword@example.com", password: "abc" } }
    end

    assert_response :unprocessable_entity
    assert_select "p", text: /too short \(minimum is 8 characters\)/
    assert_select "p", text: /uppercase and lowercase/
    assert_select "p", text: /at least one number/
    assert_select "p", text: /at least one special character/
  end

  test "sign-up rejects a password longer than 72 bytes" do
    assert_no_difference "User.count" do
      post registration_url, params: { user: { email: "longpassword@example.com", password: "Aa1!" + "a" * 69 } }
    end

    assert_response :unprocessable_entity
    assert_select "p", text: /maximum is 72 bytes/
  end

end
