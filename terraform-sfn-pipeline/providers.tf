provider "aws" {
  profile = var.aws_profile
  region  = var.aws_region

  default_tags {
    tags = {
      Project   = "goit-mlops06-course"
      Lesson    = "tema-10-automated-training"
      ManagedBy = "terraform"
    }
  }
}

data "aws_caller_identity" "current" {}
