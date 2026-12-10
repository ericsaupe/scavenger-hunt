# frozen_string_literal: true

module RemoteControl
  extend ActiveSupport::Concern

  private

  def set_hunt
    @hunt = Hunt.find_by!(code: params[:hunt_code].upcase)
  end

  def require_remote
    return if @hunt.remote_holder?(cookies[:user_id])

    respond_to do |format|
      format.html do
        flash[:warning] = "Take the remote to control the presentation"
        redirect_to hunt_presenter_path(@hunt.code.upcase)
      end
      format.any { head :forbidden }
    end
  end
end
